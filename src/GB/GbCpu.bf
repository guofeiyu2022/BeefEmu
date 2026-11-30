// Ported from ares (ISC license), ares/gb/cpu/*
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
//
// ares runs the CPU, PPU, APU and the cartridge (RTC) as cooperative threads whose clocks are compared on
// every T-cycle. A fiber switch per T-cycle is far too slow here, so the threads are simulated: the CPU is the
// only thread that ever synchronizes the others (the others only ever yield back to the CPU), so after every
// CPU T-cycle the other threads are entered while `thread.clock < cpu.clock` and run until `cpu.clock < thread.clock`,
// exactly the rule of Thread::synchronize(). Each thread's main() was turned into a resumable Tick().
using System;

namespace BeefEmu.GB;

// Thread clock bookkeeping (ares/scheduler/thread.hpp)
struct GbThread
{
	public const uint64 Second = 0x7fff'ffff'ffff'ffffUL;
	public uint64 clock;
	public uint64 scalar;
	public uint64 frequency;
	public uint32 uniqueID;

	public void SetFrequency(double f) mut
	{
		frequency = (uint64)(f + 0.5);
		scalar = Second / frequency;
	}

	[Inline] public void Step(uint32 clocks) mut { clock += scalar * clocks; }
}

struct GbCpuStatus
{
	public uint8 interruptLatch;
	public bool hblank;
	public bool hdmaPending;
	public bool timerLine;

	// $ff00 JOYP
	public uint8 joyp; // n4
	public bool p14, p15;

	// $ff01 SB
	public uint8 serialData;
	public uint8 serialBits; // n4

	// $ff02 SC
	public bool serialClock, serialSpeed, serialTransfer;

	// $ff04 DIV
	public uint16 div;

	// $ff05..$ff07
	public uint8 tima, tma;
	public uint8 timerClock; // n2
	public bool timerEnable;

	// $ff0f IF
	public uint8 interruptFlag; // n5

	// $ff4c KEY0
	public bool cgbMode, opriEnable;

	// $ff4d KEY1
	public bool speedSwitch, speedDouble;

	// $ff51-$ff54 HDMA1-4
	public uint16 dmaSource, dmaTarget;

	// $ff55 HDMA5
	public uint8 dmaLength; // n7
	public bool hdmaActive;

	// $ff6c OPRI
	public bool opri;

	// $ff70 SVBK
	public uint8 wramBank; // n3 (stored 4 bits like ares: data.bit(0,3) into n3 truncates to 3)

	// $ff72-$ff75
	public uint8 ff72, ff73, ff74, ff75;

	// $ffff IE
	public uint8 interruptEnable;
}

class GbCpu
{
	public const int IrqVblank = 0, IrqStat = 1, IrqTimer = 2, IrqSerial = 3, IrqJoypad = 4;

	public Gb mGb;
	public GbThread mTh;
	public uint8[] mWram = new uint8[32 * 1024] ~ delete _; // GB = 8KB, GBC = 32KB
	public uint8[] mHram = new uint8[128] ~ delete _;
	public GbCpuStatus mStatus;
	// the last PPU/APU/cart references are cached for the hot Step() path
	GbPpu mPpu;
	GbApu mApu;
	GbCart mCart;

	public this(Gb gb)
	{
		mGb = gb;
	}

	public void Link()
	{
		mPpu = mGb.mPpu;
		mApu = mGb.mApu;
		mCart = mGb.mCart;
	}

	public bool LowSpeed => !mStatus.speedDouble;
	public bool HighSpeed => mStatus.speedDouble;

	public void Power()
	{
		mTh.uniqueID = 1;
		mTh.SetFrequency(4 * 1024 * 1024);
		mTh.clock = 0;
		Sm83Power();

		for (int i < mWram.Count) mWram[i] = 0;
		for (int i < mHram.Count) mHram[i] = 0;

		mStatus = default;
		mStatus.wramBank = 1;

		// TODO (ares): validate this for models other than dmg ABC/mgb
		mStatus.div = 8;

		if (mGb.mCgb) mStatus.cgbMode = true;
	}

	public void Main()
	{
		// HALT / STOP: ares loops inside the instruction, here the loop is one iteration per call
		if (mHalt) { Halt(); return; }
		if (mStop) { Stop(); return; }

		if (mPpu.mStatus.ly < 144 && mStatus.hdmaPending)
		{
			PerformHdma();
			mStatus.hdmaPending = false;
		}

		// are interrupts enabled?
		if (mIme)
		{
			// are any interrupts pending?
			if (mStatus.interruptLatch != 0)
			{
				Idle();
				Idle();
				Idle();
				mIme = false;
				Write(--mSp, (uint8)(mPc >> 8)); // upper byte may write to IE before it is polled again
				uint8 mask = (uint8)(mStatus.interruptFlag & mStatus.interruptEnable);
				Write(--mSp, (uint8)(mPc >> 0)); // lower byte write to IE has no effect
				if (mask != 0)
				{
					int interruptID = 0;
					while (((mask >> interruptID) & 1) == 0) interruptID++; // highest priority = lowest bit
					Lower(interruptID);
					mPc = (uint16)(0x0040 + interruptID * 8);
				}
				else
				{
					// if push(PCH) writes to IE and disables all requested interrupts, PC is forced to zero
					mPc = 0x0000;
				}
			}
		}

		Instruction();
	}

	public bool Raised(int interruptID) => ((mStatus.interruptFlag >> interruptID) & 1) != 0;

	public void Raise(int interruptID)
	{
		mStatus.interruptFlag |= (uint8)(1 << interruptID);
		if (((mStatus.interruptEnable >> interruptID) & 1) != 0)
		{
			mHalt = false;
			if (interruptID == IrqJoypad) mStop = false;
		}
	}

	public void Lower(int interruptID)
	{
		mStatus.interruptFlag &= (uint8)~(1 << interruptID);
	}

	public bool Stoppable()
	{
		mStatus.div = 0;

		if (mStatus.speedSwitch)
		{
			mStatus.speedSwitch = false;
			mStatus.speedDouble = !mStatus.speedDouble;
			if (!mStatus.speedDouble) mTh.SetFrequency(4 * 1024 * 1024);
			else mTh.SetFrequency(8 * 1024 * 1024);
			return false;
		}

		return true;
	}

	// ---- io.cpp --------------------------------------------------------------------------------

	uint16 WramAddress(uint32 address)
	{
		var address;
		address &= 0x1fff;
		if (address < 0x1000) return (uint16)address;
		int bank = mStatus.wramBank + (mStatus.wramBank == 0 ? 1 : 0);
		return (uint16)(bank << 12 | (int)(address & 0xfff));
	}

	public void JoypPoll()
	{
		let c = mGb.mControls;
		c.Poll();

		int dpad = 0;
		if (!c.rightLatch) dpad |= 1;
		if (!c.leftLatch) dpad |= 2;
		if (!c.upLatch) dpad |= 4;
		if (!c.downLatch) dpad |= 8;

		int button = 0;
		if (!c.a) button |= 1;
		if (!c.b) button |= 2;
		if (!c.select) button |= 4;
		if (!c.start) button |= 8;

		int joyp = 0xf;
		if (!mStatus.p14) joyp &= dpad;
		if (!mStatus.p15) joyp &= button;
		mStatus.joyp = (uint8)joyp;

		if (mStatus.joyp != 0xf) Raise(IrqJoypad);
	}

	// readIO(cycle 2): returns the incoming `data` unchanged when the address is not handled here
	public uint8 ReadIO(uint32 address, uint8 data)
	{
		if (address <= 0xbfff) return data;
		if (address >= 0xc000 && address <= 0xfdff) return mWram[WramAddress(address)];
		if (address >= 0xff80 && address <= 0xfffe) return mHram[address & 0x7f];

		bool cgb = mGb.mCgb;
		switch (address)
		{
		case 0xff00: // JOYP
			{
				JoypPoll();
				int d = data;
				d = (d & ~0x3f) | (mStatus.joyp & 0xf) | (mStatus.p14 ? 0x10 : 0) | (mStatus.p15 ? 0x20 : 0);
				return (uint8)d;
			}
		case 0xff01: return mStatus.serialData;
		case 0xff02: // SC
			{
				int d = data;
				d = (d & ~0x83) | (mStatus.serialClock ? 1 : 0) | ((mStatus.serialSpeed || !cgb) ? 2 : 0) | (mStatus.serialTransfer ? 0x80 : 0);
				return (uint8)d;
			}
		case 0xff04: return (uint8)(mStatus.div >> 8);
		case 0xff05: return mStatus.tima;
		case 0xff06: return mStatus.tma;
		case 0xff07: // TAC
			{
				int d = data;
				d = (d & ~7) | (mStatus.timerClock & 3) | (mStatus.timerEnable ? 4 : 0);
				return (uint8)d;
			}
		case 0xff0f: // IF
			return (uint8)((data & ~0x1f) | (mStatus.interruptFlag & 0x1f));
		case 0xff4d: // KEY1
			if (cgb && mStatus.cgbMode)
				return (uint8)((data & ~0x81) | (mStatus.speedSwitch ? 1 : 0) | (mStatus.speedDouble ? 0x80 : 0));
		case 0xff55: // HDMA5
			if (cgb && mStatus.cgbMode)
				return (uint8)((data & ~0xff) | (mStatus.dmaLength & 0x7f) | (!mStatus.hdmaActive ? 0x80 : 0));
		case 0xff56: // RP (unemulated)
			if (cgb && mStatus.cgbMode) return 0x02;
		case 0xff6c: // OPRI
			if (cgb) return (uint8)((data & ~1) | (mStatus.opri ? 1 : 0));
		case 0xff70: // SVBK
			if (cgb && mStatus.cgbMode) return mStatus.wramBank;
		case 0xff72: if (cgb) return mStatus.ff72;
		case 0xff73: if (cgb) return mStatus.ff73;
		case 0xff74: if (cgb) return mStatus.ff74;
		case 0xff75: if (cgb) return (uint8)((data & ~0x70) | ((mStatus.ff75 & 7) << 4));
		case 0xffff: return mStatus.interruptEnable;
		default: {}
		}
		return data;
	}

	// writeIO(cycle 2)
	public void WriteIO(uint32 address, uint8 data)
	{
		if (address <= 0xbfff) return;
		if (address >= 0xc000 && address <= 0xfdff) { mWram[WramAddress(address)] = data; return; }
		if (address >= 0xff80 && address <= 0xfffe) { mHram[address & 0x7f] = data; return; }

		bool cgb = mGb.mCgb;
		switch (address)
		{
		case 0xff00: // JOYP
			mStatus.p14 = (data & 0x10) != 0;
			mStatus.p15 = (data & 0x20) != 0;
		case 0xff01: mStatus.serialData = data;
		case 0xff02: // SC
			mStatus.serialClock = (data & 1) != 0;
			mStatus.serialSpeed = ((data & 2) != 0) && cgb;
			mStatus.serialTransfer = (data & 0x80) != 0;
			if (mStatus.serialTransfer) mStatus.serialBits = 8;
		case 0xff04: mStatus.div = 0;
		case 0xff05: mStatus.tima = data;
		case 0xff06: mStatus.tma = data;
		case 0xff07: // TAC
			mStatus.timerClock = (uint8)(data & 3);
			mStatus.timerEnable = (data & 4) != 0;
		case 0xff0f: mStatus.interruptFlag = (uint8)(data & 0x1f);
		case 0xff4c: // KEY0
			if (cgb && mGb.mCart.mBootromEnable)
			{
				mStatus.cgbMode = (data & 0x0c) == 0;
				mStatus.opriEnable = (data & 8) != 0;
			}
		case 0xff4d: // KEY1
			if (cgb && mStatus.cgbMode) mStatus.speedSwitch = (data & 1) != 0;
		case 0xff51: // HDMA1
			if (cgb && mStatus.cgbMode) mStatus.dmaSource = (uint16)((mStatus.dmaSource & 0x00ff) | ((int)data << 8));
		case 0xff52: // HDMA2
			if (cgb && mStatus.cgbMode) mStatus.dmaSource = (uint16)((mStatus.dmaSource & 0xff0f) | (data & 0xf0));
		case 0xff53: // HDMA3
			if (cgb && mStatus.cgbMode) mStatus.dmaTarget = (uint16)((mStatus.dmaTarget & 0x00ff) | ((int)data << 8));
		case 0xff54: // HDMA4
			if (cgb && mStatus.cgbMode) mStatus.dmaTarget = (uint16)((mStatus.dmaTarget & 0xff0f) | (data & 0xf0));
		case 0xff55: // HDMA5
			if (cgb && mStatus.cgbMode)
			{
				// 1->0 transistion stops an active HDMA (and does not trigger GDMA)
				if (mStatus.hdmaActive && (data & 0x80) == 0)
				{
					mStatus.dmaLength = (uint8)(data & 0x7f);
					mStatus.hdmaActive = false;
					return;
				}

				mStatus.dmaLength = (uint8)(data & 0x7f);
				HdmaTrigger(mStatus.hblank, true);
				mStatus.hdmaActive = (data & 0x80) != 0;

				// GDMA
				if ((data & 0x80) == 0)
				{
					Step(4);
					while (true)
					{
						for (int loop < 16)
						{
							uint16 src = mStatus.dmaSource++;
							uint16 dst = mStatus.dmaTarget++;
							WriteDMA(dst, ReadDMA(src, 0xff));
						}
						Step(2U << (mStatus.speedDouble ? 1 : 0));
						bool more = mStatus.dmaLength != 0;
						mStatus.dmaLength = (uint8)((mStatus.dmaLength - 1) & 0x7f);
						if (!more) break;
					}
				}
			}
		case 0xff56: {} // RP
		case 0xff6c: // OPRI
			if (cgb && (mGb.mCart.mBootromEnable || mStatus.opriEnable)) mStatus.opri = (data & 1) != 0;
		case 0xff72: if (cgb) mStatus.ff72 = data;
		case 0xff73: if (cgb) mStatus.ff73 = data;
		case 0xff74: if (cgb) mStatus.ff74 = data;
		case 0xff75: if (cgb) mStatus.ff75 = (uint8)((data >> 4) & 7);
		case 0xff70: // SVBK
			if (cgb && mStatus.cgbMode) mStatus.wramBank = (uint8)(data & 7);
		case 0xffff: mStatus.interruptEnable = data;
		default: {}
		}
	}

	// ---- memory.cpp ----------------------------------------------------------------------------


	void Stop() { Idle(); }

	void Halt()
	{
		Idle();
		if (mStatus.interruptLatch != 0) mHalt = false;
	}

	public void HaltBugTrigger()
	{
		// halt bug is triggered when IME is off, and IE & IF != 0
		// does not properly emulate two halts in a rom
		if (!mIme && mStatus.interruptLatch != 0)
		{
			mHaltBug = true;
		}
	}

	public void Idle()
	{
		if (mEi) { mEi = false; mIme = true; }
		Step();
		Step();
		mStatus.interruptLatch = (uint8)(mStatus.interruptFlag & mStatus.interruptEnable);
		Step();
		Step();
	}

	// ares calls bus.read(cycle, ...) at cycles 0..4 with a step() between each pair; only cycle 2 (and the
	// cycle-independent NR52) ever drive data, so the others are skipped.
	public uint8 Read(uint16 address)
	{
		if (mEi) { mEi = false; mIme = true; }
		Step();
		Step();
		uint8 data = mGb.BusRead(address);
		mStatus.interruptLatch = (uint8)(mStatus.interruptFlag & mStatus.interruptEnable);
		Step();
		Step();
		if (address == 0xff26) data &= mApu.ReadIO(address, 0xff);
		return data;
	}

	// writes act at cycle 2 and cycle 4 (NR14/NR24/NR34/NR44/NR52, LCDC, STAT)
	public void Write(uint16 address, uint8 data)
	{
		if (mEi) { mEi = false; mIme = true; }
		Step();
		Step();
		mGb.BusWrite2(address, data);
		Step();
		Step();
		mGb.BusWrite4(address, data);
		mStatus.interruptLatch = (uint8)(mStatus.interruptFlag & mStatus.interruptEnable);
	}

	// VRAM DMA source can only be ROM or RAM
	uint8 ReadDMA(uint16 address, uint8 data)
	{
		if (address < 0x8000) return mGb.BusRead(address); // 0000-7fff
		if (address < 0xa000) return data;                 // 8000-9fff
		if (address < 0xe000) return mGb.BusRead(address); // a000-dfff
		return data;                                       // e000-ffff
	}

	// VRAM DMA target is always VRAM
	void WriteDMA(uint16 address, uint8 data)
	{
		mGb.BusWrite((uint16)(0x8000 | (address & 0x1fff)), data);
	}

	// ---- timing.cpp ----------------------------------------------------------------------------
	//70224 clocks/frame
	//  456 clocks/scanline
	//  154 scanlines/frame

	public void Step() { Step(1); }

	public void Step(uint32 clocks)
	{
		// determine which bit of DIV is used to check timer state
		int timerBit = 9;
		if (mStatus.timerClock != 0) timerBit = mStatus.timerClock * 2 + 1;

		for (uint32 n = 0; n < clocks; n++)
		{
			if (!mStop) mStatus.div++;

			// tick timer on falling edge
			bool timerLineNew = (((mStatus.div >> timerBit) & 1) != 0) && mStatus.timerEnable;
			if (!timerLineNew && mStatus.timerLine) TimerTick();

			if ((mStatus.div & 0x1ff) == 0) Timer8192hz(); // serial
			if ((mStatus.div & 0xfff) == 0) Timer1024hz(); // joypad

			mStatus.timerLine = timerLineNew;

			mTh.Step(1);
			// Thread::synchronize(): cart, ppu, apu in scheduler order
			if (mCart.mTh.clock < mTh.clock) mCart.RunThread();
			if (mPpu.mTh.clock < mTh.clock) mPpu.RunThread();
			if (mApu.mTh.clock < mTh.clock) mApu.RunThread();
		}
	}

	void TimerTick()
	{
		if (++mStatus.tima == 0)
		{
			mStatus.tima = mStatus.tma;
			Raise(IrqTimer);
		}
	}

	void Timer8192hz()
	{
		if (mStatus.serialTransfer && mStatus.serialClock)
		{
			mStatus.serialData = (uint8)((mStatus.serialData << 1) | 1);
			mStatus.serialBits = (uint8)((mStatus.serialBits - 1) & 0xf);
			if (mStatus.serialBits == 0)
			{
				mStatus.serialTransfer = false;
				Raise(IrqSerial);
			}
		}
	}

	void Timer1024hz()
	{
		JoypPoll();
	}

	public void HblankIn()
	{
		HdmaTrigger(true, mStatus.hdmaActive);
		mStatus.hblank = true;
	}

	public void HblankOut()
	{
		mStatus.hblank = false;
	}

	void HdmaTrigger(bool hblank, bool active)
	{
		// HDMA is triggered on rising edge of combined signal
		bool previousState = mStatus.hdmaActive && mStatus.hblank;
		bool newState = active && hblank;
		mStatus.hdmaPending = !previousState && newState;
	}

	void PerformHdma()
	{
		Step(4);
		for (int loop < 16)
		{
			uint16 src = mStatus.dmaSource++;
			uint16 dst = mStatus.dmaTarget++;
			WriteDMA(dst, ReadDMA(src, 0xff));
			Step(2U << (mStatus.speedDouble ? 1 : 0));
		}
		bool wasZero = mStatus.dmaLength == 0;
		mStatus.dmaLength = (uint8)((mStatus.dmaLength - 1) & 0x7f);
		if (wasZero) mStatus.hdmaActive = false;
	}
}
