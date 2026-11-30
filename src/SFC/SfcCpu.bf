// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
// Port of ares/sfc/cpu (Ricoh 5A22: 65C816 + DMA/HDMA, timers, interrupts, ALU, joypad auto-poll).
using System;

namespace BeefEmu.SFC;

class CpuChannel
{
	public uint32 id;

	// $420b / $420c
	public bool dmaEnable;
	public bool hdmaEnable;

	// $43x0
	public uint32 transferMode = 7; // n3
	public bool fixedTransfer = true;
	public bool reverseTransfer = true;
	public bool unused = true;
	public bool indirect = true;
	public bool direction = true;

	// $43x1
	public uint32 targetAddress = 0xff;
	// $43x2-$43x3
	public uint32 sourceAddress = 0xffff;
	// $43x4
	public uint32 sourceBank = 0xff;
	// $43x5-$43x6 (union with indirectAddress)
	public uint32 transferSize = 0xffff;
	// $43x7
	public uint32 indirectBank = 0xff;
	// $43x8-$43x9
	public uint32 hdmaAddress = 0xffff;
	// $43xa
	public uint32 lineCounter = 0xff;
	// $43xb/$43xf
	public uint32 unknown = 0xff;

	// internal state
	public bool hdmaCompleted;
	public bool hdmaDoTransfer;

	public void Reset(uint32 id)
	{
		this.id = id;
		dmaEnable = false; hdmaEnable = false;
		transferMode = 7; fixedTransfer = true; reverseTransfer = true; unused = true; indirect = true; direction = true;
		targetAddress = 0xff; sourceAddress = 0xffff; sourceBank = 0xff; transferSize = 0xffff;
		indirectBank = 0xff; hdmaAddress = 0xffff; lineCounter = 0xff; unknown = 0xff;
		hdmaCompleted = false; hdmaDoTransfer = false;
	}
}

class Cpu : Wdc65816, IThreadMain
{
	Sfc mSys;
	public Thread mThread;
	public PpuCounter mCounter;

	public uint8[128 * 1024] mWram;

	// counter
	uint32 mCntCpu, mCntDma;

	// status
	uint32 mClockCount;
	bool mIrqLock;
	uint32 mDramRefreshPosition;
	uint32 mDramRefresh; // 0 = not refreshed; 1 = refresh active; 2 = refresh inactive
	uint32 mHdmaSetupPosition;
	bool mHdmaSetupTriggered;
	uint32 mHdmaPosition;
	bool mHdmaTriggered;
	bool mNmiValid, mNmiLine, mNmiTransition, mNmiPending, mNmiHold;
	bool mIrqValid, mIrqLine, mIrqTransition, mIrqPending, mIrqHold;
	bool mResetPending;
	bool mInterruptPending;
	bool mDmaActive, mDmaPending, mHdmaPending;
	bool mHdmaMode; // 0 = init, 1 = run
	uint32 mAutoJoypadCounter = 33; // state machine; 4224 / 128 = 33 (inactive)
	uint32 mAutoJoypadPort1, mAutoJoypadPort2; // n2
	bool mCpuLatch;
	bool mAutoJoypadLatch;

	// io
	uint32 mWramAddress; // n17
	bool mHirqEnable, mVirqEnable, mIrqEnable, mNmiEnable, mAutoJoypadPoll;
	uint32 mPio = 0xff;
	uint32 mWrmpya = 0xff, mWrmpyb = 0xff;
	uint32 mWrdiva = 0xffff, mWrdivb = 0xff;
	uint32 mHtime = (0x1ff + 1) << 2; // n12
	uint32 mVtime = 0x1ff;            // n9
	uint32 mRomSpeed = 8;
	uint32 mVersion = 2;
	uint32 mRddiv, mRdmpy; // n16
	uint32 mJoy1, mJoy2, mJoy3, mJoy4;

	// alu
	uint32 mMpyctr, mDivctr, mShift;

	CpuChannel[8] mChannels;

	public this(Sfc sys)
	{
		mSys = sys;
		mThread = new Thread(sys.mSched, this);
		mCounter = new PpuCounter(sys);
		mCounter.mScanline = new () => Scanline();
		for (int i < 8) mChannels[i] = new CpuChannel();
	}

	public ~this()
	{
		delete mThread;
		delete mCounter;
		for (int i < 8) delete mChannels[i];
	}

	public override bool InterruptPending() => mInterruptPending;
	public uint32 Pio() => mPio;
	public bool Refresh() => mDramRefresh == 1;
	public override bool Synchronizing() => false;

	public void Main()
	{
		if (Wai) { InstructionWait(); return; }
		if (Stp) { InstructionStop(); return; }

		if (!mInterruptPending)
		{
			Instruction();
			return;
		}

		if (mNmiPending)
		{
			mNmiPending = false;
			Vector = EF ? 0xfffa : 0xffea;
			Interrupt();
			return;
		}

		if (mIrqPending)
		{
			mIrqPending = false;
			Vector = EF ? 0xfffe : 0xffee;
			Interrupt();
			return;
		}

		if (mResetPending)
		{
			mResetPending = false;
			StepClocks(132);
			Vector = 0xfffc;
			Interrupt(); // H=186
			return;
		}

		mInterruptPending = false;
	}

	public void Map()
	{
		mSys.mBus.Map(new (a, d) => ReadRAM(a, d), new (a, d) => WriteRAM(a, d), "00-3f,80-bf:0000-1fff", 0x2000);
		mSys.mBus.Map(new (a, d) => ReadRAM(a, d), new (a, d) => WriteRAM(a, d), "7e-7f:0000-ffff", 0x20000);
		mSys.mBus.Map(new (a, d) => ReadAPU(a, d), new (a, d) => WriteAPU(a, d), "00-3f,80-bf:2140-217f");
		mSys.mBus.Map(new (a, d) => ReadCPU(a, d), new (a, d) => WriteCPU(a, d), "00-3f,80-bf:2180-2183,4016-4017,4200-421f");
		mSys.mBus.Map(new (a, d) => ReadDMA(a, d), new (a, d) => WriteDMA(a, d), "00-3f,80-bf:4300-437f");
	}

	public void Power(bool reset)
	{
		PowerCore();
		mThread.Create(mSys.mCpuFrequency);
		mCounter.Reset();

		if (!reset)
		{
			uint32 seed = 0x9e3779b9;
			for (int i < 131072) { seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5; mWram[i] = (uint8)seed; }
		}

		for (uint32 id < 8) mChannels[id].Reset(id);

		mCntCpu = 0; mCntDma = 0;

		mWramAddress = 0;
		mHirqEnable = false; mVirqEnable = false; mIrqEnable = false; mNmiEnable = false; mAutoJoypadPoll = false;
		mPio = 0xff;
		mWrmpya = 0xff; mWrmpyb = 0xff;
		mWrdiva = 0xffff; mWrdivb = 0xff;
		mHtime = (0x1ff + 1) << 2;
		mVtime = 0x1ff;
		mRomSpeed = 8;
		mVersion = 2;
		mRddiv = 0; mRdmpy = 0;
		mJoy1 = 0; mJoy2 = 0; mJoy3 = 0; mJoy4 = 0;

		mMpyctr = 0; mDivctr = 0; mShift = 0;

		mClockCount = 0;
		mIrqLock = false;
		mDramRefresh = 0;
		mHdmaSetupTriggered = false;
		mHdmaTriggered = false;
		mNmiValid = false; mNmiLine = false; mNmiTransition = false; mNmiPending = false; mNmiHold = false;
		mIrqValid = false; mIrqLine = false; mIrqTransition = false; mIrqPending = false; mIrqHold = false;
		mDmaActive = false; mDmaPending = false; mHdmaPending = false; mHdmaMode = false;
		mAutoJoypadCounter = 33;
		mAutoJoypadPort1 = 0; mAutoJoypadPort2 = 0;
		mCpuLatch = false; mAutoJoypadLatch = false;

		mDramRefreshPosition = (mVersion == 1 ? 530 : 538);
		mHdmaSetupPosition = (mVersion == 1 ? 12 + 8 - DmaCounter() : 12 + DmaCounter());
		mHdmaPosition = 1104;
		mResetPending = true;
		mInterruptPending = true;
	}

	// ---- memory.cpp ----
	public override void Idle()
	{
		mClockCount = 6;
		DmaEdge();
		StepClocks(6);
		AluEdge();
	}

	public override uint8 Read(uint32 addressIn)
	{
		uint32 address = addressIn & 0xffffff;
		mClockCount = Wait(address);
		DmaEdge();
		Mar = address;
		StepClocks(mClockCount - 4);
		uint8 data = mSys.mBus.Read(address, (uint8)Mdr);
		StepClocks(4);
		AluEdge();
		// $00-3f,80-bf:4000-43ff reads are internal to CPU, and do not update the MDR
		if ((address & 0x40fc00) != 0x4000) Mdr = data;
		return data;
	}

	public override void Write(uint32 addressIn, uint8 data)
	{
		uint32 address = addressIn & 0xffffff;
		AluEdge();
		mClockCount = Wait(address);
		DmaEdge();
		Mar = address;
		StepClocks(mClockCount);
		Mdr = data;
		mSys.mBus.Write(address, data);
	}

	[Inline] uint32 Wait(uint32 address)
	{
		// 00-3f,80-bf:8000-ffff; 40-7f,c0-ff:0000-ffff
		if ((address & 0x408000) != 0) return (address & 0x800000) != 0 ? mRomSpeed : 8;

		// 00-3f,80-bf:0000-1fff,6000-7fff
		if (((address + 0x6000) & 0x4000) != 0) return 8;

		// 00-3f,80-bf:2000-3fff,4200-5fff
		if (((address - 0x4000) & 0x7e00) != 0) return 6;

		// 00-3f,80-bf:4000-41ff
		return 12;
	}

	// ---- io.cpp ----
	uint8 ReadRAM(uint32 address, uint8 data) => mWram[address];

	uint8 ReadAPU(uint32 address, uint8 data)
	{
		mThread.Synchronize(mSys.mSmp.mThread);
		return mSys.mSmp.PortRead(address & 3);
	}

	uint8 ReadCPU(uint32 address, uint8 dataIn)
	{
		uint32 data = dataIn;
		switch (address & 0xffff)
		{
		case 0x2180: // WMDATA
			{
				uint32 a = mWramAddress;
				mWramAddress = (mWramAddress + 1) & 0x1ffff;
				return mSys.mBus.Read(0x7e0000 | a, dataIn);
			}
		case 0x4016: // JOYSER0
			data = (data & ~3U) | (mSys.mPort1.Data() & 3);
			return (uint8)data;
		case 0x4017: // JOYSER1
			data = (data & ~3U) | (mSys.mPort2.Data() & 3);
			data = (data & ~0x1cU) | 0x1c; // these pins are connected to GND
			return (uint8)data;
		case 0x4210: // RDNMI
			data = (data & ~0x0fU) | (mVersion & 15);
			data = (data & ~0x80U) | (Rdnmi() ? 0x80U : 0U);
			return (uint8)data;
		case 0x4211: // TIMEUP
			data = (data & ~0x80U) | (Timeup() ? 0x80U : 0U);
			return (uint8)data;
		case 0x4212: // HVBJOY
			data = (data & ~1U) | ((mAutoJoypadPoll && mAutoJoypadCounter < 33) ? 1U : 0U);
			data = (data & ~0x40U) | ((mCounter.Hcounter() <= 2 || mCounter.Hcounter() >= 1096) ? 0x40U : 0U); // Hblank
			data = (data & ~0x80U) | ((mCounter.Vcounter() >= mSys.mPpu.Vdisp()) ? 0x80U : 0U); // Vblank
			return (uint8)data;
		case 0x4213: return (uint8)mPio; // RDIO
		case 0x4214: return (uint8)(mRddiv & 0xff); // RDDIVL
		case 0x4215: return (uint8)((mRddiv >> 8) & 0xff); // RDDIVH
		case 0x4216: return (uint8)(mRdmpy & 0xff); // RDMPYL
		case 0x4217: return (uint8)((mRdmpy >> 8) & 0xff); // RDMPYH
		case 0x4218: return (uint8)(mJoy1 & 0xff); // JOY1L
		case 0x4219: return (uint8)((mJoy1 >> 8) & 0xff);
		case 0x421a: return (uint8)(mJoy2 & 0xff);
		case 0x421b: return (uint8)((mJoy2 >> 8) & 0xff);
		case 0x421c: return (uint8)(mJoy3 & 0xff);
		case 0x421d: return (uint8)((mJoy3 >> 8) & 0xff);
		case 0x421e: return (uint8)(mJoy4 & 0xff);
		case 0x421f: return (uint8)((mJoy4 >> 8) & 0xff);
		default: break;
		}
		return (uint8)data;
	}

	uint8 ReadDMA(uint32 address, uint8 dataIn)
	{
		uint32 data = dataIn;
		let channel = mChannels[(address >> 4) & 7];

		switch (address & 0xff8f)
		{
		case 0x4300: // DMAPx
			data = (data & ~7U) | channel.transferMode;
			data = (data & ~8U) | (channel.fixedTransfer ? 8U : 0U);
			data = (data & ~0x10U) | (channel.reverseTransfer ? 0x10U : 0U);
			data = (data & ~0x20U) | (channel.unused ? 0x20U : 0U);
			data = (data & ~0x40U) | (channel.indirect ? 0x40U : 0U);
			data = (data & ~0x80U) | (channel.direction ? 0x80U : 0U);
			return (uint8)data;
		case 0x4301: return (uint8)channel.targetAddress; // BBADx
		case 0x4302: return (uint8)(channel.sourceAddress & 0xff); // A1TxL
		case 0x4303: return (uint8)((channel.sourceAddress >> 8) & 0xff); // A1TxH
		case 0x4304: return (uint8)channel.sourceBank; // A1Bx
		case 0x4305: return (uint8)(channel.transferSize & 0xff); // DASxL
		case 0x4306: return (uint8)((channel.transferSize >> 8) & 0xff); // DASxH
		case 0x4307: return (uint8)channel.indirectBank; // DASBx
		case 0x4308: return (uint8)(channel.hdmaAddress & 0xff); // A2AxL
		case 0x4309: return (uint8)((channel.hdmaAddress >> 8) & 0xff); // A2AxH
		case 0x430a: return (uint8)channel.lineCounter; // NTRLx
		case 0x430b: return (uint8)channel.unknown; // ???x
		case 0x430f: return (uint8)channel.unknown; // ???x (mirror of $43xb)
		default: break;
		}
		return (uint8)data;
	}

	void WriteRAM(uint32 address, uint8 data) { mWram[address] = data; }

	void WriteAPU(uint32 address, uint8 data)
	{
		mThread.Synchronize(mSys.mSmp.mThread);
		mSys.mSmp.PortWrite(address & 3, data);
	}

	void WriteCPU(uint32 address, uint8 dataIn)
	{
		uint32 data = dataIn;
		switch (address & 0xffff)
		{
		case 0x2180: // WMDATA
			{
				uint32 a = mWramAddress;
				mWramAddress = (mWramAddress + 1) & 0x1ffff;
				mSys.mBus.Write(0x7e0000 | a, dataIn);
			}
		case 0x2181: mWramAddress = (mWramAddress & ~0xffU) | (data & 0xff); // WMADDL
		case 0x2182: mWramAddress = (mWramAddress & ~0xff00U) | ((data & 0xff) << 8); // WMADDM
		case 0x2183: mWramAddress = (mWramAddress & ~0x10000U) | ((data & 1) << 16); // WMADDH
		case 0x4016: // JOYSER0
			// bit 0 is shared between JOYSER0 and JOYSER1: strobing $4016.d0 affects both controller port latches.
			mCpuLatch = (data & 1) != 0;
			mSys.mPort1.Latch(mAutoJoypadLatch || mCpuLatch);
			mSys.mPort2.Latch(mAutoJoypadLatch || mCpuLatch);
		case 0x4200: // NMITIMEN
			mAutoJoypadPoll = (data & 1) != 0;
			if (mAutoJoypadCounter == 0)
			{
				// allow controller latches during this time
				mAutoJoypadLatch = mAutoJoypadPoll;
				mSys.mPort1.Latch(mAutoJoypadLatch || mCpuLatch);
				mSys.mPort2.Latch(mAutoJoypadLatch || mCpuLatch);
			}
			else if (!mAutoJoypadPoll && mAutoJoypadCounter >= 2)
			{
				mAutoJoypadCounter = 33;
			}
			NmitimenUpdate(data);
		case 0x4201: // WRIO
			if ((mPio & 0x80) != 0 && (data & 0x80) == 0) mSys.mPpu.LatchCounters();
			mPio = data;
		case 0x4202: mWrmpya = data; // WRMPYA
		case 0x4203: // WRMPYB
			mRdmpy = 0;
			if (mMpyctr != 0 || mDivctr != 0) return;

			mWrmpyb = data;
			mRddiv = ((mWrmpyb << 8) | mWrmpya) & 0xffff;

			mMpyctr = 8; // perform multiplication over the next eight cycles
			mShift = mWrmpyb;
		case 0x4204: mWrdiva = (mWrdiva & 0xff00) | (data & 0xff); // WRDIVL
		case 0x4205: mWrdiva = (mWrdiva & 0x00ff) | ((data & 0xff) << 8); // WRDIVH
		case 0x4206: // WRDIVB
			mRdmpy = mWrdiva;
			if (mMpyctr != 0 || mDivctr != 0) return;

			mWrdivb = data;

			mDivctr = 16; // perform division over the next sixteen cycles
			mShift = mWrdivb << 16;
		case 0x4207: // HTIMEL
			mHtime = ((mHtime >> 2) - 1) & 0xfff;
			mHtime = (mHtime & ~0xffU) | (data & 0xff);
			mHtime = ((mHtime + 1) << 2) & 0xfff;
			IrqPoll();
		case 0x4208: // HTIMEH
			mHtime = ((mHtime >> 2) - 1) & 0xfff;
			mHtime = (mHtime & ~0x100U) | ((data & 1) << 8);
			mHtime = ((mHtime + 1) << 2) & 0xfff;
			IrqPoll();
		case 0x4209: // VTIMEL
			mVtime = (mVtime & ~0xffU) | (data & 0xff);
			IrqPoll();
		case 0x420a: // VTIMEH
			mVtime = (mVtime & ~0x100U) | ((data & 1) << 8);
			IrqPoll();
		case 0x420b: // DMAEN
			for (int n < 8) mChannels[n].dmaEnable = ((data >> n) & 1) != 0;
			if (data != 0) mDmaPending = true;
		case 0x420c: // HDMAEN
			for (int n < 8) mChannels[n].hdmaEnable = ((data >> n) & 1) != 0;
		case 0x420d: // MEMSEL
			mRomSpeed = (data & 1) != 0 ? 6 : 8;
		default: break;
		}
	}

	void WriteDMA(uint32 address, uint8 dataIn)
	{
		uint32 data = dataIn;
		let channel = mChannels[(address >> 4) & 7];

		switch (address & 0xff8f)
		{
		case 0x4300: // DMAPx
			channel.transferMode = data & 7;
			channel.fixedTransfer = (data & 8) != 0;
			channel.reverseTransfer = (data & 0x10) != 0;
			channel.unused = (data & 0x20) != 0;
			channel.indirect = (data & 0x40) != 0;
			channel.direction = (data & 0x80) != 0;
		case 0x4301: channel.targetAddress = data; // BBADx
		case 0x4302: channel.sourceAddress = (channel.sourceAddress & 0xff00) | (data & 0xff); // A1TxL
		case 0x4303: channel.sourceAddress = (channel.sourceAddress & 0x00ff) | ((data & 0xff) << 8); // A1TxH
		case 0x4304: channel.sourceBank = data; // A1Bx
		case 0x4305: channel.transferSize = (channel.transferSize & 0xff00) | (data & 0xff); // DASxL
		case 0x4306: channel.transferSize = (channel.transferSize & 0x00ff) | ((data & 0xff) << 8); // DASxH
		case 0x4307: channel.indirectBank = data; // DASBx
		case 0x4308: channel.hdmaAddress = (channel.hdmaAddress & 0xff00) | (data & 0xff); // A2AxL
		case 0x4309: channel.hdmaAddress = (channel.hdmaAddress & 0x00ff) | ((data & 0xff) << 8); // A2AxH
		case 0x430a: channel.lineCounter = data; // NTRLx
		case 0x430b: channel.unknown = data; // ???x
		case 0x430f: channel.unknown = data; // ???x (mirror of $43xb)
		default: break;
		}
	}

	// ---- timing.cpp ----
	// DMA clock divider
	[Inline] uint32 DmaCounter() => mCntCpu & 7;
	// joypad auto-poll clock divider
	[Inline] uint32 JoypadCounter() => mCntCpu & 127;

	public void StepClocks(uint32 clocks)
	{
		mIrqLock = false;
		uint32 ticks = clocks >> 1;
		while (ticks-- > 0)
		{
			mCntCpu += 2;
			mCounter.Tick();
			if ((mCounter.Hcounter() & 2) != 0) { NmiPoll(); IrqPoll(); }
			if (JoypadCounter() == 0) JoypadEdge();
		}

		if (mDramRefresh == 0 && mCounter.Hcounter() >= mDramRefreshPosition)
		{
			// note: pattern should technically be 5-3, 5-3, 5-3, 5-3, 5-3 per logic analyzer
			// result averages out the same as no coprocessor polls refresh() at > frequency()/2
			mDramRefresh = 1; StepClocks(6); mDramRefresh = 2; StepClocks(2); AluEdge();
			mDramRefresh = 1; StepClocks(6); mDramRefresh = 2; StepClocks(2); AluEdge();
			mDramRefresh = 1; StepClocks(6); mDramRefresh = 2; StepClocks(2); AluEdge();
			mDramRefresh = 1; StepClocks(6); mDramRefresh = 2; StepClocks(2); AluEdge();
			mDramRefresh = 1; StepClocks(6); mDramRefresh = 2; StepClocks(2); AluEdge();
		}

		if (!mHdmaSetupTriggered && mCounter.Hcounter() >= mHdmaSetupPosition)
		{
			mHdmaSetupTriggered = true;
			HdmaReset();
			if (HdmaEnable())
			{
				mHdmaPending = true;
				mHdmaMode = false;
			}
		}

		if (!mHdmaTriggered && mCounter.Hcounter() >= mHdmaPosition)
		{
			mHdmaTriggered = true;
			if (HdmaActive())
			{
				mHdmaPending = true;
				mHdmaMode = true;
			}
		}

		mThread.Step(clocks);
		// peripherals / coprocessors would be synchronized here (none implemented yet)
	}

	// called by ppu.tick() when Hcounter=0
	void Scanline()
	{
		// forcefully sync S-CPU to other processors, in case chips are not communicating
		mThread.Synchronize(mSys.mSmp.mThread, mSys.mPpu.mThread);

		if (mCounter.Vcounter() == 0)
		{
			// HDMA setup triggers once every frame
			mHdmaSetupPosition = (mVersion == 1 ? 12 + 8 - DmaCounter() : 12 + DmaCounter());
			mHdmaSetupTriggered = false;

			mAutoJoypadCounter = 33; // 33 = inactive
		}

		// DRAM refresh occurs once every scanline
		if (mVersion == 2) mDramRefreshPosition = 530 + 8 - DmaCounter();
		mDramRefresh = 0;

		// HDMA triggers once every visible scanline
		if (mCounter.Vcounter() < mSys.mPpu.Vdisp())
		{
			mHdmaPosition = 1104;
			mHdmaTriggered = false;
		}
	}

	[Inline] void AluEdge()
	{
		if (mMpyctr != 0)
		{
			mMpyctr--;
			if ((mRddiv & 1) != 0) mRdmpy = (mRdmpy + mShift) & 0xffff;
			mRddiv >>= 1;
			mShift <<= 1;
		}

		if (mDivctr != 0)
		{
			mDivctr--;
			mRddiv = (mRddiv << 1) & 0xffff;
			mShift >>= 1;
			if (mRdmpy >= mShift)
			{
				mRdmpy = (mRdmpy - mShift) & 0xffff;
				mRddiv |= 1;
			}
		}
	}

	[Inline] void DmaEdge()
	{
		// H/DMA pending && DMA inactive?
		// .. Run one full CPU cycle
		// .. HDMA pending && HDMA enabled ? DMA sync + HDMA run
		// .. DMA pending && DMA enabled ? DMA sync + DMA run
		// .... HDMA during DMA && HDMA enabled ? DMA sync + HDMA run
		// .. Run one bus CPU cycle
		// .. CPU sync

		if (mDmaActive)
		{
			if (mHdmaPending)
			{
				mHdmaPending = false;
				if (HdmaEnable())
				{
					if (!DmaEnable())
					{
						mCntDma = 8 - DmaCounter();
						StepClocks(mCntDma);
					}
					if (!mHdmaMode) HdmaSetup(); else HdmaRun();
					if (!DmaEnable())
					{
						StepClocks((uint32)(mClockCount - mCntDma % mClockCount));
						mDmaActive = false;
					}
				}
			}

			if (mDmaPending)
			{
				mDmaPending = false;
				if (DmaEnable())
				{
					mCntDma = 8 - DmaCounter();
					StepClocks(mCntDma);
					DmaRun();
					StepClocks((uint32)(mClockCount - mCntDma % mClockCount));
					mDmaActive = false;
				}
			}
		}

		if (!mDmaActive)
		{
			if (mDmaPending || mHdmaPending)
			{
				mDmaActive = true;
			}
		}
	}

	// called every 128 clocks; see StepClocks()
	[Inline] void JoypadEdge()
	{
		if (mCounter.Vcounter() == mSys.mPpu.Vdisp() && (mCntCpu & 255) == 0 && mCounter.Hcounter() >= 130 && mCounter.Hcounter() <= 384)
		{
			// begin new polling sequence
			mAutoJoypadCounter = 0;
		}
		else
		{
			// stop after polling has been completed for this frame
			if (mAutoJoypadCounter >= 33) return;

			mAutoJoypadCounter++;
		}

		if (mAutoJoypadCounter == 0)
		{
			// latch controller states on the first polling cycle
			mAutoJoypadLatch = mAutoJoypadPoll;
			mSys.mPort1.Latch(mAutoJoypadLatch || mCpuLatch);
			mSys.mPort2.Latch(mAutoJoypadLatch || mCpuLatch);
			if (mAutoJoypadPoll)
			{
				// shift registers are cleared to zero at start of auto-joypad polling
				mJoy1 = 0;
				mJoy2 = 0;
				mJoy3 = 0;
				mJoy4 = 0;
			}
		}

		if (mAutoJoypadCounter == 1)
		{
			// release latch and begin reading on the second cycle
			mAutoJoypadLatch = false;
			mSys.mPort1.Latch(mAutoJoypadLatch || mCpuLatch);
			mSys.mPort2.Latch(mAutoJoypadLatch || mCpuLatch);
		}

		if (mAutoJoypadCounter != 1 && !mAutoJoypadPoll)
		{
			// if auto-joypad polling is disabled at this point skip the rest of the polling
			mAutoJoypadCounter = 33;
			return;
		}

		if (mAutoJoypadCounter >= 2)
		{
			// sixteen bits are shifted into joy{1-4}, one bit per 256 clocks
			// the bits are read on one 128-clock cycle and written on the next
			if ((mAutoJoypadCounter & 1) == 0)
			{
				mAutoJoypadPort1 = mSys.mPort1.Data() & 3;
				mAutoJoypadPort2 = mSys.mPort2.Data() & 3;
			}
			else
			{
				mJoy1 = ((mJoy1 << 1) | (mAutoJoypadPort1 & 1)) & 0xffff;
				mJoy2 = ((mJoy2 << 1) | (mAutoJoypadPort2 & 1)) & 0xffff;
				mJoy3 = ((mJoy3 << 1) | ((mAutoJoypadPort1 >> 1) & 1)) & 0xffff;
				mJoy4 = ((mJoy4 << 1) | ((mAutoJoypadPort2 >> 1) & 1)) & 0xffff;
			}
		}
	}

	// ---- irq.cpp ----
	// nmiPoll() and irqPoll() are called once every four clock cycles; as NMI steps by scanlines (divisible by 4)
	// and IRQ by PPU 4-cycle dots.
	[Inline] void NmiPoll()
	{
		// NMI hold
		if (mNmiHold && true)
		{
			// boolean::lower(): true if the value went from 1 to 0
			mNmiHold = false;
			if (mNmiEnable) mNmiTransition = true;
		}

		// NMI test
		bool nmiNow = mCounter.Vcounter(2) >= mSys.mPpu.Vdisp();
		if (mNmiValid != nmiNow)
		{
			mNmiValid = nmiNow;
			mNmiLine = mNmiValid;
			if (mNmiLine) mNmiHold = true; // hold /NMI for four cycles
		}
	}

	[Inline] void IrqPoll()
	{
		// IRQ hold
		mIrqHold = false;
		if (mIrqLine && mIrqEnable)
		{
			mIrqTransition = true;
		}

		// IRQ test
		bool test = mIrqEnable
			&& (!mVirqEnable || mCounter.Vcounter(10) == mVtime)
			&& (!mHirqEnable || mCounter.Hcounter(10) == mHtime)
			&& (mCounter.Vcounter(6) != 0 || mCounter.Hcounter(6) != 0); // IRQs cannot trigger on last dot of fields
		// boolean::raise(value): true if the value went from 0 to 1
		bool raised = !mIrqValid && test;
		mIrqValid = test;
		if (raised) { mIrqLine = true; mIrqHold = true; } // hold /IRQ for four cycles
	}

	void NmitimenUpdate(uint32 data)
	{
		mHirqEnable = ((data >> 4) & 1) != 0;
		mVirqEnable = ((data >> 5) & 1) != 0;
		mIrqEnable = mHirqEnable || mVirqEnable;

		if (mVirqEnable && !mHirqEnable && mIrqLine)
		{
			mIrqTransition = true;
		}
		else if (!mIrqEnable)
		{
			mIrqLine = false;
			mIrqTransition = false;
		}

		bool nmiRaised = !mNmiEnable && ((data >> 7) & 1) != 0;
		mNmiEnable = ((data >> 7) & 1) != 0;
		if (nmiRaised && mNmiLine)
		{
			mNmiTransition = true;
		}

		mIrqLock = true;
	}

	bool Rdnmi()
	{
		bool result = mNmiLine;
		if (!mNmiHold)
		{
			mNmiLine = false;
		}
		return result;
	}

	bool Timeup()
	{
		bool result = mIrqLine;
		if (!mIrqHold)
		{
			mIrqLine = false;
			mIrqTransition = false;
		}
		return result;
	}

	[Inline] bool NmiTest()
	{
		if (!mNmiTransition) return false;
		mNmiTransition = false;
		Wai = false;
		return true;
	}

	[Inline] bool IrqTest()
	{
		if (!mIrqTransition && !mIrq) return false;
		mIrqTransition = false;
		Wai = false;
		return !IF;
	}

	// used to test for NMI/IRQ, which can trigger on the edge of every opcode. test one cycle early to simulate
	// two-stage pipeline of the 65816 CPU. status.irqLock is used to simulate hardware delay before interrupts can
	// trigger during certain events (immediately after DMA, writes to $4200, etc)
	public override void LastCycle()
	{
		if (!mIrqLock)
		{
			if (NmiTest()) { mNmiPending = true; mInterruptPending = true; }
			if (IrqTest()) { mIrqPending = true; mInterruptPending = true; }
		}
	}

	// ---- dma.cpp ----
	bool DmaEnable()
	{
		for (int i < 8) if (mChannels[i].dmaEnable) return true;
		return false;
	}

	bool HdmaEnable()
	{
		for (int i < 8) if (mChannels[i].hdmaEnable) return true;
		return false;
	}

	bool HdmaActive()
	{
		for (int i < 8) if (ChHdmaActive(mChannels[i])) return true;
		return false;
	}

	void DmaRun()
	{
		mCntDma += 8;
		StepClocks(8);
		DmaEdge();
		for (int i < 8) ChDmaRun(mChannels[i]);
		mIrqLock = true;
	}

	void HdmaReset()
	{
		for (int i < 8) { mChannels[i].hdmaCompleted = false; mChannels[i].hdmaDoTransfer = false; }
	}

	void HdmaSetup()
	{
		mCntDma += 8;
		StepClocks(8);
		for (int i < 8) ChHdmaSetup(mChannels[i]);
		mIrqLock = true;
	}

	void HdmaRun()
	{
		mCntDma += 8;
		StepClocks(8);
		for (int i < 8) ChHdmaTransfer(mChannels[i]);
		for (int i < 8) ChHdmaAdvance(mChannels[i]);
		mIrqLock = true;
	}

	void ChStep(uint32 clocks)
	{
		mCntDma += clocks;
		StepClocks(clocks);
	}

	static bool ValidA(uint32 address)
	{
		// A-bus cannot access the B-bus or CPU I/O registers
		if ((address & 0x40ff00) == 0x2100) return false; // 00-3f,80-bf:2100-21ff
		if ((address & 0x40fe00) == 0x4000) return false; // 00-3f,80-bf:4000-41ff
		if ((address & 0x40ffe0) == 0x4200) return false; // 00-3f,80-bf:4200-421f
		if ((address & 0x40ff80) == 0x4300) return false; // 00-3f,80-bf:4300-437f
		return true;
	}

	uint8 ChReadA(uint32 address)
	{
		ChStep(4);
		Mdr = ValidA(address) ? mSys.mBus.Read(address, (uint8)Mdr) : 0;
		ChStep(4);
		return (uint8)Mdr;
	}

	uint8 ChReadB(uint32 address, bool valid)
	{
		ChStep(4);
		Mdr = valid ? mSys.mBus.Read(0x2100 | (address & 0xff), (uint8)Mdr) : 0;
		ChStep(4);
		return (uint8)Mdr;
	}

	void ChWriteA(uint32 address, uint8 data)
	{
		if (ValidA(address)) mSys.mBus.Write(address, data);
	}

	void ChWriteB(uint32 address, uint8 data, bool valid)
	{
		if (valid) mSys.mBus.Write(0x2100 | (address & 0xff), data);
	}

	void ChTransfer(CpuChannel ch, uint32 addressA, uint32 index)
	{
		uint32 addressB = ch.targetAddress;
		switch (ch.transferMode)
		{
		case 1, 5: addressB += index & 1;
		case 3, 7: addressB += (index >> 1) & 1;
		case 4: addressB += index;
		default: break;
		}
		addressB &= 0xff;

		// transfers from WRAM to WRAM are invalid
		bool valid = addressB != 0x80 || ((addressA & 0xfe0000) != 0x7e0000 && (addressA & 0x40e000) != 0x0000);

		Mar = addressA;
		if (!ch.direction)
		{
			let data = ChReadA(addressA);
			ChWriteB(addressB, data, valid);
		}
		else
		{
			let data = ChReadB(addressB, valid);
			ChWriteA(addressA, data);
		}
	}

	void ChDmaRun(CpuChannel ch)
	{
		if (!ch.dmaEnable) return;

		ChStep(8);
		DmaEdge();

		uint32 index = 0;
		repeat
		{
			ChTransfer(ch, (ch.sourceBank << 16) | ch.sourceAddress, index);
			index = (index + 1) & 3;
			if (!ch.fixedTransfer)
			{
				if (!ch.reverseTransfer) ch.sourceAddress = (ch.sourceAddress + 1) & 0xffff;
				else ch.sourceAddress = (ch.sourceAddress - 1) & 0xffff;
			}
			DmaEdge();
			if (!ch.dmaEnable) break;
			ch.transferSize = (ch.transferSize - 1) & 0xffff;
		}
		while (ch.transferSize != 0);

		ch.dmaEnable = false;
	}

	bool ChHdmaActive(CpuChannel ch) => ch.hdmaEnable && !ch.hdmaCompleted;

	bool ChHdmaFinished(CpuChannel ch)
	{
		for (uint32 n = ch.id + 1; n < 8; n++)
			if (ChHdmaActive(mChannels[n])) return false;
		return true;
	}

	void ChHdmaSetup(CpuChannel ch)
	{
		ch.hdmaDoTransfer = true; // note: needs hardware verification
		if (!ch.hdmaEnable) return;

		ch.dmaEnable = false; // HDMA will stop active DMA mid-transfer
		ch.hdmaAddress = ch.sourceAddress;
		ch.lineCounter = 0;
		ChHdmaReload(ch);
	}

	void ChHdmaReload(CpuChannel ch)
	{
		Mar = (ch.sourceBank << 16) | ch.hdmaAddress;
		uint32 data = ChReadA(Mar);

		if ((ch.lineCounter & 0x7f) == 0)
		{
			ch.lineCounter = data;
			ch.hdmaAddress = (ch.hdmaAddress + 1) & 0xffff;

			ch.hdmaCompleted = ch.lineCounter == 0;
			ch.hdmaDoTransfer = !ch.hdmaCompleted;

			if (ch.indirect)
			{
				Mar = (ch.sourceBank << 16) | ch.hdmaAddress;
				ch.hdmaAddress = (ch.hdmaAddress + 1) & 0xffff;
				data = ChReadA(Mar);
				ch.transferSize = (data << 8) | 0x00; // todo (ares): should 0x00 be indirectAddress >> 8 ?
				if (ch.hdmaCompleted && ChHdmaFinished(ch)) return;

				Mar = (ch.sourceBank << 16) | ch.hdmaAddress;
				ch.hdmaAddress = (ch.hdmaAddress + 1) & 0xffff;
				data = ChReadA(Mar);
				ch.transferSize = ((data << 8) | (ch.transferSize >> 8)) & 0xffff;
			}
		}
	}

	static readonly uint32[8] HdmaLengths = .(1, 2, 2, 4, 4, 4, 2, 4);

	void ChHdmaTransfer(CpuChannel ch)
	{
		if (!ChHdmaActive(ch)) return;
		ch.dmaEnable = false; // HDMA will stop active DMA mid-transfer
		if (!ch.hdmaDoTransfer) return;

		for (uint32 index < HdmaLengths[ch.transferMode])
		{
			uint32 address;
			if (!ch.indirect)
			{
				address = (ch.sourceBank << 16) | ch.hdmaAddress;
				ch.hdmaAddress = (ch.hdmaAddress + 1) & 0xffff;
			}
			else
			{
				address = (ch.indirectBank << 16) | ch.transferSize;
				ch.transferSize = (ch.transferSize + 1) & 0xffff;
			}
			ChTransfer(ch, address, index & 3);
		}
	}

	void ChHdmaAdvance(CpuChannel ch)
	{
		if (!ChHdmaActive(ch)) return;
		ch.lineCounter = (ch.lineCounter - 1) & 0xff;
		ch.hdmaDoTransfer = ((ch.lineCounter >> 7) & 1) != 0;
		ChHdmaReload(ch);
	}
}
