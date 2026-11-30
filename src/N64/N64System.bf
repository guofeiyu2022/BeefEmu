// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
// The Nintendo 64 machine (ares/n64/system/system.cpp + memory/bus.hpp): owns the scheduler, the CPU and every RCP
// component, implements IBus for the CPU, power / HLE boot and the frame loop.
using System;
using System.Collections;

namespace BeefEmu.N64;

class N64System : IBus
{
	public const uint32 Frequency = 93'750'000 * 2;
	public const uint32 VideoFrequencyNtsc = 48'681'818;
	public const uint32 VideoFrequencyPal = 49'656'530;

	public static bool sVerbose; // print "unusual" diagnostics (ares debug(unusual, ...))

	public Scheduler mSched = new .();
	public Queue mQueue = new .();
	public Cpu mCpu;
	public Mi mMi;
	public Ri mRi;
	public Rdram mRdram;
	public Pi mPi;
	public Si mSi;
	public Pif mPif;
	public Cic mCic;
	public Cartridge mCart;
	public Rsp mRsp;
	public Rdp mRdp;
	public Vi mVi;
	public Ai mAi;
	public Gamepad mPad1;

	public bool mExpansionPak = true;
	bool mPal;
	uint32 mRandState = 0x2545F491;

	public int64 mFrameCounter;   // frames produced by the VI (screen->frame())
	int64 mExitedFrame;
	public int64 mSyncCount;      // OnSynchronize calls (instruction-count proxy)
	public int64 mUnusualCount;
	public uint32 mUnusualFirst;
	public bool mEntryReached;    // CPU PC reached the (relocated) ROM header entry point
	public int64 mEntrySync;
	public uint32 mEntryPc;
	bool mPowered;

	public bool IsPal => mPal;
	public uint32 VideoFrequency => mPal ? VideoFrequencyPal : VideoFrequencyNtsc;

	public this()
	{
		mSched.InitHost();
		mMi = new .(this);
		mRi = new .(this);
		mRdram = new .(this);
		mPi = new .(this);
		mSi = new .(this);
		mPif = new .(this);
		mCic = new .(this);
		mCart = new .(this);
		mRsp = new .(this);
		mRdp = new .(this);
		mVi = new .(this);
		mAi = new .(this);
		mPad1 = new .(this);
		mRdram.Load(mExpansionPak);
		mCpu = N64Boot.CreateCpu(mSched, this);
	}

	public ~this()
	{
		delete mCpu; // removes its thread from the scheduler
		mPi.Unload();
		delete mCart;
		delete mPad1;
		delete mAi;
		delete mVi;
		delete mRdp;
		delete mRsp;
		delete mCic;
		delete mPif;
		delete mSi;
		delete mPi;
		delete mRdram;
		delete mRi;
		delete mMi;
		delete mQueue;
		delete mSched;
	}

	// ---- helpers used by the components ----
	public uint32 Rand()
	{
		var x = mRandState;
		x ^= x << 13;
		x ^= x >> 17;
		x ^= x << 5;
		mRandState = x;
		return x;
	}

	public void Unusual(StringView msg)
	{
		mUnusualCount++;
		if (sVerbose && mUnusualCount <= 40) Console.WriteLine(msg);
	}

	public Gamepad GetController(int port) => port == 0 ? mPad1 : null;

	public void OnFrame() { mFrameCounter++; }

	// ---- loading ----
	public bool LoadRom(Span<uint8> file, String error)
	{
		if (!mCart.Load(file, error)) return false;
		mPal = mCart.IsPal;
		return true;
	}

	// ---- system.cpp: power ----
	public void Power()
	{
		mQueue.Reset();
		mSched.Reset();
		mFrameCounter = 0;
		mExitedFrame = 0;
		mSyncCount = 0;
		mEntryReached = false;
		mUnusualCount = 0;
		mRandState = 0x2545F491;

		mCart.Power();
		mRdram.Power();
		mMi.Power();
		mVi.Power();
		mAi.Power();
		mPi.Power();
		mPif.Power();
		mCic.Power(mCart.mCic);
		mRi.Power();
		mSi.Power();
		N64Boot.PowerCpu(mCpu);
		mRsp.Power();
		mRdp.Power();

		// the CPU is the only thread known to the scheduler
		mSched.Power(mSched.mThreads[0]);
		mPowered = true;

		PowerHle();
	}

	// HLE boot: replaces the PIF ROM's IPL1/IPL2 (no PIF ROM image is available).
	void PowerHle()
	{
		// PIF Init: CIC hello + osInfo / seed handshake (ares mainHLE Init)
		mPif.MainHle();
		uint32 osInfoWord = mPif.RamReadWord(0x24);

		// IPL1 programs PI_BSD_DOM1_* from the cartridge header word (LAT, PWD, PGS, RLS)
		uint32 header = mCart.RomWord(0);
		mPi.IoWrite(0x0460'0014, header >> 24 & 0xff);
		mPi.IoWrite(0x0460'0018, header >> 16 & 0xff);
		mPi.IoWrite(0x0460'001c, header >> 8 & 0xff);
		mPi.IoWrite(0x0460'0020, header >> 0 & 0xff);

		// IPL2: command 0x10 (ROM lockout)
		mPif.RamWriteCommand(0x10);
		mPif.MainHle();

		// IPL2: command 0x20 (get checksum): IPL2 computes the checksum of IPL3 and stores it at PIF RAM 0x32..0x37
		uint64 sum = Cartridge.Ipl2Checksum(mCic.mSeed, mCart.RomData + 0x40);
		if (sum != mCic.mChecksum)
			Unusual("[N64System] IPL2 checksum of the ROM does not match the detected CIC");
		for (uint32 i < 6) mPif.RamWriteByte(0x32 + i, (uint32)(sum >> (40 - 8 * (int)i)) & 0xff);
		mPif.RamWriteCommand(0x20);
		mPif.MainHle();

		// IPL2: command 0x40 (compare checksum); prints "invalid IPL2 checksum" on mismatch
		mPif.RamWriteCommand(0x40);
		mPif.MainHle();
		mPif.RamWriteCommand(0x00);
		mPif.mClock = 0;

		// IPL2 copies ROM[0x000..0xFFF] to SP DMEM
		for (uint32 i < 1024) mRsp.SetDmemWord(i * 4, mCart.RomWord(i * 4));

		N64Boot.ApplyHleBootState(mCpu, osInfoWord, mPal);
	}

	// ---- frame loop (ares system.run(): cpu.main() until vi.refreshed) ----
	public void RunFrame()
	{
		int64 start = mFrameCounter;
		int guard = 0;
		while (mFrameCounter == start && guard++ < 16)
			mSched.Enter();
		if (mVi.mFramePending) mVi.Refresh();
	}

	// ---- IBus ----
	public bool FrameRefreshed
	{
		get { return mVi.mRefreshed; }
		set { mVi.mRefreshed = value; }
	}

	static uint64 Extract(int size, uint32 address, uint32 word)
	{
		switch (size)
		{
		case Sz.Byte: return (word >> (24 - 8 * (int)(address & 3))) & 0xff;
		case Sz.Half: return (word >> (16 - 8 * (int)(address & 2))) & 0xffff;
		default: return word;
		}
	}

	static uint32 Insert(int size, uint32 address, uint64 data)
	{
		switch (size)
		{
		case Sz.Byte: return (uint32)(data << (24 - 8 * (int)(address & 3)));
		case Sz.Half: return (uint32)(data << (16 - 8 * (int)(address & 2)));
		case Sz.Word: return (uint32)data;
		default: return (uint32)(data >> 32);
		}
	}

	void FreezeUnmapped(uint32 address)
	{
		Unusual("[Bus::freezeUnmapped] CPU frozen because of access to RCP unmapped area");
		mCpu.SetSysadFrozen(true);
	}

	void FreezeUncached(uint32 address)
	{
		Unusual("[Bus::freezeUncached] CPU frozen because of cached access to non-RDRAM area");
		mCpu.SetSysadFrozen(true);
	}

	void FreezeDualRead(uint32 address)
	{
		Unusual("[Bus::freezeDualRead] CPU frozen because of 64-bit read from non-RDRAM area");
		mCpu.SetSysadFrozen(true);
	}

	// bus.hpp: Bus::read<Size>. Memory::RCP<T>::read first takes DefaultReadCycles * 2 clocks.
	public uint64 Read(int size, uint32 address, RBusDevice device)
	{
		if (address <= 0x03ff'ffff) return mMi.ReadRdram(size, address, device);
		if (size == Sz.Dual) { FreezeDualRead(address); return 0; }

		uint32 word;
		if (address <= 0x0407'ffff) { mCpu.Step(40); word = mRsp.ReadWord(address); }
		else if (address <= 0x040b'ffff) { mCpu.Step(40); word = mRsp.StatusReadWord(address); }
		else if (address <= 0x040f'ffff) { FreezeUnmapped(address); return 0; }
		else if (address <= 0x041f'ffff) { mCpu.Step(40); word = mRdp.ReadWord(address); }
		else if (address <= 0x042f'ffff) { mCpu.Step(40); word = mRdp.IoReadWord(address); }
		else if (address <= 0x043f'ffff) { mCpu.Step(40); word = mMi.ReadWord(address); }
		else if (address <= 0x044f'ffff) { mCpu.Step(40); word = mVi.ReadWord(address); }
		else if (address <= 0x045f'ffff) { mCpu.Step(40); word = mAi.ReadWord(address); }
		else if (address <= 0x046f'ffff) { mCpu.Step(40); word = mPi.ReadWord(address); }
		else if (address <= 0x047f'ffff) { mCpu.Step(40); word = mRi.ReadWord(address); }
		else if (address <= 0x048f'ffff) { mCpu.Step(40); word = mSi.ReadWord(address); }
		else if (address <= 0x04ff'ffff) { FreezeUnmapped(address); return 0; }
		else if (address <= 0x1fbf'ffff) { mCpu.Step(40); word = mPi.ReadWord(address); }
		else if (address <= 0x1fcf'ffff) { mCpu.Step(40); word = mSi.ReadWord(address); }
		else if (address <= 0x7fff'ffff) { mCpu.Step(40); word = mPi.ReadWord(address); }
		else { FreezeUnmapped(address); return 0; }
		return Extract(size, address, word);
	}

	public void Write(int size, uint32 address, uint64 data, RBusDevice device)
	{
		if (address <= 0x03ff'ffff) { mMi.WriteRdram(size, address, data, device); return; }

		let word = Insert(size, address, data);
		if (address <= 0x0407'ffff) mRsp.WriteWord(address, word);
		else if (address <= 0x040b'ffff) mRsp.StatusWriteWord(address, word);
		else if (address <= 0x040f'ffff) FreezeUnmapped(address);
		else if (address <= 0x041f'ffff) mRdp.WriteWord(address, word);
		else if (address <= 0x042f'ffff) mRdp.IoWriteWord(address, word);
		else if (address <= 0x043f'ffff) mMi.WriteWord(address, word);
		else if (address <= 0x044f'ffff) mVi.WriteWord(address, word);
		else if (address <= 0x045f'ffff) mAi.WriteWord(address, word);
		else if (address <= 0x046f'ffff) mPi.WriteWord(address, word);
		else if (address <= 0x047f'ffff) mRi.WriteWord(address, word);
		else if (address <= 0x048f'ffff) mSi.WriteWord(address, word);
		else if (address <= 0x04ff'ffff) FreezeUnmapped(address);
		else if (address <= 0x1fbf'ffff) mPi.WriteWord(address, word);
		else if (address <= 0x1fcf'ffff) mSi.WriteWord(address, word);
		else if (address <= 0x7fff'ffff) mPi.WriteWord(address, word);
		else FreezeUnmapped(address);
	}

	public bool ReadBurst(int kind, uint32 address, uint32* data)
	{
		RBusDevice device = kind == Sz.DCache ? .VR4300_DCACHE : .VR4300_ICACHE;
		if (address <= 0x03ff'ffff)
		{
			mMi.ReadRdramBurst(kind, address, data, device);
			return true;
		}
		FreezeUncached(address);
		return false;
	}

	public bool WriteBurst(int kind, uint32 address, uint32* data)
	{
		RBusDevice device = kind == Sz.DCache ? .VR4300_DCACHE : .VR4300_ICACHE;
		if (address <= 0x03ff'ffff)
		{
			mMi.WriteRdramBurst(kind, address, data, device);
			return true;
		}
		FreezeUncached(address);
		return false;
	}

	// CPU::synchronize(): the part after the CPU's own clock bookkeeping
	public void OnSynchronize(int64 clocks)
	{
		mSyncCount++;
		mVi.mClock -= clocks;
		mAi.mClock -= clocks;
		mRsp.mClock -= clocks;
		mRdp.mClock -= clocks;
		mPif.mClock -= clocks;
		mVi.Main();
		mAi.Main();
		mRsp.Main();
		mRdp.Main();
		mPif.Main();

		mQueue.Advance((uint32)clocks);
		uint32 ev;
		while (mQueue.Next(out ev))
		{
			switch (ev)
			{
			case QueueEvent.PI_DMA_Read: mPi.DmaFinished();
			case QueueEvent.PI_DMA_Write: mPi.DmaFinished();
			case QueueEvent.PI_BUS_Write: mPi.WriteFinished();
			case QueueEvent.SI_DMA_Read: mSi.DmaRead();
			case QueueEvent.SI_DMA_Write: mSi.DmaWrite();
			case QueueEvent.SI_BUS_Write: mSi.WriteFinished();
			case QueueEvent.EEPROM_Write: mCart.EepromFinish();
			case QueueEvent.Flash_Complete: mCart.FlashFinish();
			default: // RTC_Tick: no RTC
			}
		}

		if (!mEntryReached && mPowered)
		{
			uint32 pc = (uint32)mCpu.Pc;
			uint32 entry = mCart.RomWord(8);
			// IPL3 jumps to the header entry point; 6103 / 6106 subtract a constant first
			if (pc == entry || pc == entry - 0x10'0000 || pc == entry - 0x20'0000 || pc == entry + 0x10'0000)
			{
				if (pc >= 0x8000'0000 && pc < 0x8040'0000 && mSyncCount > 1000)
				{
					mEntryReached = true;
					mEntrySync = mSyncCount;
					mEntryPc = pc;
				}
			}
		}

		// frame finished: leave the scheduler (the CPU resumes here on the next RunFrame)
		if (mFrameCounter != mExitedFrame)
		{
			mExitedFrame = mFrameCounter;
			// only when running on the CPU fiber (tests drive OnSynchronize directly from the host)
			if (mSched.mThreads.Count > 0 && mSched.mThreads[0].Active) mSched.Exit();
		}
	}
}
