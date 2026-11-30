// Ported from ares (ISC license), ares/gba/cpu/*
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
using System;

namespace BeefEmu.GBA;

// ares IO: a device that owns a range of the 0x04000000 register space, accessed byte by byte.
interface IIo
{
	uint8 ReadIO(uint32 address);
	void WriteIO(uint32 address, uint8 data);
}

static class IoBus
{
	public static uint32 Read(IIo io, uint32 mode, uint32 address)
	{
		var address;
		uint32 word = 0;
		if ((mode & Arm7tdmi.Word) != 0)
		{
			address &= ~3U;
			word = io.ReadIO(address + 0) | ((uint32)io.ReadIO(address + 1) << 8)
				| ((uint32)io.ReadIO(address + 2) << 16) | ((uint32)io.ReadIO(address + 3) << 24);
		}
		else if ((mode & Arm7tdmi.Half) != 0)
		{
			address &= ~1U;
			word = io.ReadIO(address + 0) | ((uint32)io.ReadIO(address + 1) << 8);
			word |= word << 16;
		}
		else if ((mode & Arm7tdmi.Byte) != 0)
		{
			word = io.ReadIO(address + 0);
			word |= word << 8;
			word |= word << 16;
		}
		return word;
	}

	public static void Write(IIo io, uint32 mode, uint32 address, uint32 word)
	{
		var address;
		if ((mode & Arm7tdmi.Word) != 0)
		{
			address &= ~3U;
			io.WriteIO(address + 0, (uint8)(word >> 0));
			io.WriteIO(address + 1, (uint8)(word >> 8));
			io.WriteIO(address + 2, (uint8)(word >> 16));
			io.WriteIO(address + 3, (uint8)(word >> 24));
		}
		else if ((mode & Arm7tdmi.Half) != 0)
		{
			address &= ~1U;
			io.WriteIO(address + 0, (uint8)(word >> 0));
			io.WriteIO(address + 1, (uint8)(word >> 8));
		}
		else if ((mode & Arm7tdmi.Byte) != 0)
		{
			io.WriteIO(address + 0, (uint8)(word >> 0));
		}
	}
}

class Bus
{
	public IIo[] mIo = new IIo[0x400] ~ delete _;
	UnmappedIo mUnmapped ~ delete _;

	public this(GbaCpu cpu)
	{
		mUnmapped = new .(cpu);
	}

	public void Power()
	{
		for (int n < 0x400) mIo[n] = mUnmapped;
	}
}

class UnmappedIo : IIo
{
	GbaCpu mCpu;
	public this(GbaCpu cpu) { mCpu = cpu; }
	public uint8 ReadIO(uint32 address) => (uint8)(mCpu.mMdr >> (int)(8 * (address & 3)));
	public void WriteIO(uint32 address, uint8 data) {}
}

// uintVN: a register that keeps only its low N bits when read
class Vn
{
	public uint32 data;
	public uint32 mask;
	public uint32 Value => data & mask;
	public void SetBits(uint32 bits) { mask = (uint32)((1UL << bits) - 1); }
	public void Reset() { data = 0; }
}

class DmaChannel
{
	public uint32 id;
	public bool active;
	public int32 waiting;
	public uint32 targetMode;   // n2
	public uint32 sourceMode;   // n2
	public bool repeating;
	public bool size;           // false = half, true = word
	public bool drq;
	public uint32 timingMode;   // n2
	public bool irq;
	public bool enable;
	public Vn source = new .() ~ delete _;
	public Vn target = new .() ~ delete _;
	public Vn length = new .() ~ delete _;
	public Vn latchSource = new .() ~ delete _;
	public Vn latchTarget = new .() ~ delete _;
	public Vn latchLength = new .() ~ delete _;
	public uint32 latchData;

	public void Reset(uint32 n)
	{
		id = n; active = false; waiting = 0; targetMode = 0; sourceMode = 0; repeating = false; size = false;
		drq = false; timingMode = 0; irq = false; enable = false;
		source.Reset(); target.Reset(); length.Reset();
		latchSource.Reset(); latchTarget.Reset(); latchLength.Reset(); latchData = 0;
	}
}

class GbaTimer
{
	public uint32 id;
	public bool pending;
	public uint32 period;   // n16
	public uint32 reload;   // n16
	public uint32 frequency; // n2
	public bool cascade;
	public bool irq;
	public bool enable;
	public uint32 latchReload;     // n16
	public uint32 latchControl;    // n8
	public uint32 latchReloadFlags; // n2
	public bool latchControlFlag;

	public void Reset(uint32 n)
	{
		id = n; pending = false; period = 0; reload = 0; frequency = 0; cascade = false; irq = false; enable = false;
		latchReload = 0; latchControl = 0; latchReloadFlags = 0; latchControlFlag = false;
	}
}

class GbaCpu : Arm7tdmi, IThreadMain, IIo
{
	public struct InterruptBits
	{
		public const uint32 VBlank = 0x0001;
		public const uint32 HBlank = 0x0002;
		public const uint32 VCoincidence = 0x0004;
		public const uint32 Timer0 = 0x0008;
		public const uint32 Timer1 = 0x0010;
		public const uint32 Timer2 = 0x0020;
		public const uint32 Timer3 = 0x0040;
		public const uint32 Serial = 0x0080;
		public const uint32 DMA0 = 0x0100;
		public const uint32 DMA1 = 0x0200;
		public const uint32 DMA2 = 0x0400;
		public const uint32 DMA3 = 0x0800;
		public const uint32 Keypad = 0x1000;
		public const uint32 Cartridge = 0x2000;
	}

	Gba mGba;
	public Thread mThread;

	public uint8[] mIwram = new uint8[32 * 1024] ~ delete _;   // 32KB
	public uint8[] mEwram = new uint8[256 * 1024] ~ delete _;  // 256KB

	// ---- DMAC ----
	public DmaChannel[4] mDmaChannel;
	public bool mDmaRomBurst;
	public bool mDmaActive;
	public uint32 mDmaActiveChannel; // n2
	public bool mDmaStallingCPU;
	public bool mDmaWriteCycle;

	public GbaTimer[4] mTimer;

	// ---- Serial / Joybus (registers only) ----
	bool mSerShiftClockSelect, mSerShiftClockFrequency, mSerTransferEnableReceive, mSerTransferEnableSend, mSerStartBit;
	uint32 mSerUartFlags, mSerMode;
	bool mSerIrqEnable;
	uint32[4] mSerData;
	uint32 mSerDataMulti;

	// ---- Keypad ----
	bool mKeyEnable, mKeyCondition, mKeyConditionMet, mKeyIrq;
	bool[10] mKeyFlag;
	bool[10] mKeyStates;

	bool mJoySc, mJoySd, mJoySi, mJoySo, mJoyScMode, mJoySdMode, mJoySiMode, mJoySoMode, mJoySiIRQEnable;
	uint32 mJoyMode;
	bool mJoyResetSignal, mJoyReceiveComplete, mJoySendComplete, mJoyResetIRQEnable;
	uint32 mJoyReceive, mJoyTransmit;
	bool mJoyReceiveFlag, mJoySendFlag;
	uint32 mJoyGeneralFlag;

	// ---- IRQ ----
	bool[2] mIrqIme;
	bool mIrqSynchronizer;
	uint32[2] mIrqEnable;
	uint32[2] mIrqFlag;

	// ---- Wait ----
	uint32[4] mWaitNwait;   // n2
	bool[4] mWaitSwait;
	uint32 mWaitPhi;
	bool mWaitPrefetch;
	bool mWaitGameType;

	// ---- Memory control ----
	public bool mMemBiosSwap;
	uint32 mMemUnknown1;
	bool mMemCgbBootRomDisable;
	bool mMemEwram = true;
	uint32 mMemEwramWait = 13;
	uint32 mMemUnknown2;

	// ---- Prefetch ----
	uint16[8] mPrefetchSlot;
	uint32 mPrefetchAddr;   // read location of slot buffer
	uint32 mPrefetchLoad;   // write location of slot buffer
	int32 mPrefetchWait = 1;
	bool mPrefetchStopped = true;
	bool mPrefetchAhead;
	bool PrefetchEmpty => mPrefetchAddr == mPrefetchLoad;
	bool PrefetchFull => mPrefetchLoad - mPrefetchAddr == 16;

	// ---- Context ----
	public uint32 mClockCount;
	bool mHalted;
	bool mStopped;
	bool mBooted;
	bool mRomAccess;
	bool mTimerLatched;
	bool mBusLocked;
	bool mBurstActive;
	public uint32 mHcounter;

	uint32 mIwramBus;
	public uint32 mMdr;
	uint32 mStepCounter;
	static readonly int[4] sTimerShift = .(0, 6, 8, 10);
	public static bool sNoBatch;

	public void Describe(String s)
	{
		for (int t < 4) s.AppendF("T{}[en={} casc={} freq={} irq={} period={:X4} reload={:X4} pend={}] ", t, mTimer[t].enable, mTimer[t].cascade, mTimer[t].frequency, mTimer[t].irq, mTimer[t].period, mTimer[t].reload, mTimer[t].pending);
		s.AppendF("halted={} stopped={} IME={}/{} IE={:X4}/{:X4} IF={:X4}/{:X4} irqLine={} sync={} dispcnt-vcount={} dispstat(irqvbl={})", mHalted, mStopped, mIrqIme[0], mIrqIme[1], mIrqEnable[0], mIrqEnable[1], mIrqFlag[0], mIrqFlag[1], mIrq, mIrqSynchronizer, mGba.mDisplay.mVcounter, mGba.mDisplay.mIrqVblank);
	}

	public bool Halted => mHalted;
	public bool Stopped => mStopped;
	public uint32 Clock => mClockCount;

	public this(Gba gba)
	{
		mGba = gba;
		mThread = new Thread(gba.mSched, this);
		for (uint32 n < 4) { mDmaChannel[n] = new DmaChannel(); mTimer[n] = new GbaTimer(); }
	}

	public ~this()
	{
		for (int n < 4) { delete mDmaChannel[n]; delete mTimer[n]; }
		delete mThread;
	}

	public void Power(Bus bus)
	{
		PowerCore();
		mThread.Create(Gba.Frequency);

		for (int i < mIwram.Count) mIwram[i] = 0;
		for (int i < mEwram.Count) mEwram[i] = 0;
		for (uint32 n < 4) { mDmaChannel[n].Reset(n); mTimer[n].Reset(n); }

		mDmaRomBurst = false; mDmaActive = false; mDmaActiveChannel = 0; mDmaStallingCPU = false; mDmaWriteCycle = false;

		mSerShiftClockSelect = false; mSerShiftClockFrequency = false; mSerTransferEnableReceive = false;
		mSerTransferEnableSend = false; mSerStartBit = false; mSerUartFlags = 0; mSerMode = 0; mSerIrqEnable = false;
		for (int i < 4) mSerData[i] = 0;
		mSerDataMulti = 0;

		mKeyEnable = false; mKeyCondition = false; mKeyConditionMet = false; mKeyIrq = false;
		for (int i < 10) { mKeyFlag[i] = false; mKeyStates[i] = false; }

		mJoySc = mJoySd = mJoySi = mJoySo = mJoyScMode = mJoySdMode = mJoySiMode = mJoySoMode = mJoySiIRQEnable = false;
		mJoyMode = 0; mJoyResetSignal = false; mJoyReceiveComplete = false; mJoySendComplete = false; mJoyResetIRQEnable = false;
		mJoyReceive = 0; mJoyTransmit = 0; mJoyReceiveFlag = false; mJoySendFlag = false; mJoyGeneralFlag = 0;

		mIrqIme[0] = false; mIrqIme[1] = false; mIrqSynchronizer = false;
		mIrqEnable[0] = 0; mIrqEnable[1] = 0; mIrqFlag[0] = 0; mIrqFlag[1] = 0;

		for (int i < 4) { mWaitNwait[i] = 0; mWaitSwait[i] = false; }
		mWaitPhi = 0; mWaitPrefetch = false; mWaitGameType = false;

		mMemBiosSwap = false; mMemUnknown1 = 0; mMemCgbBootRomDisable = false; mMemEwram = true;
		mMemEwramWait = 13; mMemUnknown2 = 0;

		for (int i < 8) mPrefetchSlot[i] = 0;
		mPrefetchAddr = 0; mPrefetchLoad = 0; mPrefetchWait = 1; mPrefetchStopped = true; mPrefetchAhead = false;

		mClockCount = 0; mHalted = false; mStopped = false; mBooted = false; mRomAccess = false;
		mTimerLatched = false; mBusLocked = false; mBurstActive = false; mHcounter = 0;
		mIwramBus = 0; mMdr = 0; mStepCounter = 0;

		mDmaChannel[0].source.SetBits(27); mDmaChannel[0].latchSource.SetBits(27);
		mDmaChannel[0].target.SetBits(27); mDmaChannel[0].latchTarget.SetBits(27);
		mDmaChannel[0].length.SetBits(14); mDmaChannel[0].latchLength.SetBits(14);

		mDmaChannel[1].source.SetBits(28); mDmaChannel[1].latchSource.SetBits(28);
		mDmaChannel[1].target.SetBits(27); mDmaChannel[1].latchTarget.SetBits(27);
		mDmaChannel[1].length.SetBits(14); mDmaChannel[1].latchLength.SetBits(14);

		mDmaChannel[2].source.SetBits(28); mDmaChannel[2].latchSource.SetBits(28);
		mDmaChannel[2].target.SetBits(27); mDmaChannel[2].latchTarget.SetBits(27);
		mDmaChannel[2].length.SetBits(14); mDmaChannel[2].latchLength.SetBits(14);

		mDmaChannel[3].source.SetBits(28); mDmaChannel[3].latchSource.SetBits(28);
		mDmaChannel[3].target.SetBits(28); mDmaChannel[3].latchTarget.SetBits(28);
		mDmaChannel[3].length.SetBits(16); mDmaChannel[3].latchLength.SetBits(16);

		for (uint32 n = 0x0b0; n <= 0x0df; n++) bus.mIo[n] = this;  // DMA
		for (uint32 n = 0x100; n <= 0x10f; n++) bus.mIo[n] = this;  // Timers
		for (uint32 n = 0x120; n <= 0x12b; n++) bus.mIo[n] = this;  // Serial
		for (uint32 n = 0x130; n <= 0x133; n++) bus.mIo[n] = this;  // Keypad
		for (uint32 n = 0x134; n <= 0x15b; n++) bus.mIo[n] = this;  // Serial
		for (uint32 n = 0x200; n <= 0x20b; n++) bus.mIo[n] = this;  // System
		for (uint32 n = 0x300; n <= 0x303; n++) bus.mIo[n] = this;  // System
		// 0x080-0x083 is mirrored through the bus.mIo[0x800] special case in GetBus
	}

	// ---- cpu.cpp ---------------------------------------------------------------------------

	public void Main()
	{
		if (mStopped)
		{
			if (!mKeyConditionMet)
			{
				StepIRQ();
				mThread.Step(1);
				mThread.Synchronize();
				return;
			}
			mThread.Step(2);
			mThread.Synchronize();
			mStopped = false;
		}

		if (mHalted)
		{
			DmaRunPending();
			if ((mIrqEnable[0] & mIrqFlag[0]) == 0)
			{
				StepCycles(HaltBatch());
				return;
			}
			StepCycles(2);
			mHalted = false;
		}

		if (mGba.mCountPc != 0 && mDecode.address == mGba.mCountPc)
		{
			mGba.mCountHits++;
			if (mGba.mCountHits <= 24) Console.WriteLine($"HIT #{mGba.mCountHits} frame={mGba.mFrames} lr={R(14):X8} r0={R(0):X8} r1={R(1):X8} r2={R(2):X8} r3={R(3):X8} r4={R(4):X8} r5={R(5):X8} sp={R(13):X8}");
		}
		if (mGba.mTraceFrom >= 0 && mGba.mFrames >= mGba.mTraceFrom && mGba.mTraceLeft > 0 && (mGba.mTraceR1Lo == 0 || (R(1) >= mGba.mTraceR1Lo && R(1) <= mGba.mTraceR1Hi)) && (mGba.mTracePc == 0 || mGba.mTraceStarted || mDecode.address == mGba.mTracePc))
		{
			mGba.mTraceStarted = true;
			mGba.mTraceLeft--;
			Console.WriteLine($"next={mDecode.address:X8} lr={R(14):X8} sp={R(13):X8} op={mExecute.instruction:X8}{(mExecute.thumb ? "t" : "a")} r0={R(0):X8} r1={R(1):X8} r2={R(2):X8} r3={R(3):X8} r4={R(4):X8} r5={R(5):X8} N{(mCpsr.n ? 1 : 0)}Z{(mCpsr.z ? 1 : 0)}C{(mCpsr.c ? 1 : 0)}V{(mCpsr.v ? 1 : 0)}");
		}
		mGba.mInstrCount++;
		Instruction();
	}

	public void SetInterruptFlag(uint32 source)
	{
		mIrqFlag[1] |= source;
	}

	void StepIRQ()
	{
		if (!mDmaStallingCPU)
		{
			mIrqSynchronizer = mIrqIme[0] && (mIrqEnable[0] & mIrqFlag[0]) != 0;
			mIrqEnable[0] = mIrqEnable[1];
			mIrqFlag[0] = mIrqFlag[1];
			mIrqIme[0] = mIrqIme[1];
		}
	}

	protected override void Step(uint32 clocks) { StepCycles(clocks); }

	// While halted, how many cycles can be stepped at once without any observable difference from one-by-one:
	// no other thread falls behind (so none would be run), no timer overflows or has pending work, and the
	// periodic full synchronisation is not skipped. Returns at least 1.
	uint32 HaltBatch()
	{
		if (sNoBatch || mTimerLatched) return 1;
		uint64 n = 1024 - mStepCounter;
		Thread[2] others = .(mGba.mDisplay.mThread, mGba.mPlayer.mThread); // the only threads StepCycles syncs every step
		for (let t in others)
		{
			if (t.mClock <= mThread.mClock) return 1;
			let k = (t.mClock - mThread.mClock) / mThread.mScalar;
			if (k < n) n = k;
		}
		uint64 clk = mClockCount;
		for (int i < 4)
		{
			let tm = mTimer[i];
			if (tm.pending) return 1;
			if (!tm.enable || tm.cascade) continue;
			uint64 prescale = (uint64)sTimerMask[tm.frequency] + 1;
			uint64 untilFirst = ((clk + prescale - 1) & ~(prescale - 1)) - clk;
			uint64 overflowAt = untilFirst + (uint64)(0x10000 - tm.period - 1) * prescale;
			if (overflowAt < n) n = overflowAt;
		}
		return n < 1 ? 1 : (uint32)n;
	}

	void StepCycles(uint32 clocks)
	{
		if (clocks == 0) return;
		mHcounter += clocks;
		while (mHcounter >= 1232) mHcounter -= 1232;
		for (int n < 4)
			mDmaChannel[n].waiting = Math.Max(0, mDmaChannel[n].waiting - (int32)clocks);

		// The reference loop does, once per cycle: StepIRQ, run the timers, reload pending timers and apply latched
		// register writes. Between timer events (overflow, pending reload, latched write) the timers only count and the
		// IE/IF/IME pipeline of StepIRQ has already reached its steady state after two iterations, so such stretches are
		// fast-forwarded. Everything else still goes through the original per-cycle body.
		uint32 remaining = clocks;
		while (remaining > 0)
		{
			bool simple = !mTimerLatched && !sNoBatch;
			for (int t < 4) if (mTimer[t].pending) simple = false;

			if (simple)
			{
				uint32 n = remaining;
				uint64 clk = mClockCount;
				for (int t < 4)
				{
					let tm = mTimer[t];
					if (!tm.enable || tm.cascade) continue;
					uint64 prescale = (uint64)sTimerMask[tm.frequency] + 1;
					uint64 untilFirst = ((clk + prescale - 1) & ~(prescale - 1)) - clk; // cycles before the first boundary
					uint64 k = 0x10000 - tm.period;                                      // boundaries until overflow (>= 1)
					uint64 overflowAt = untilFirst + (k - 1) * prescale;                 // cycles before the overflowing boundary
					if (overflowAt < n) n = (uint32)overflowAt;
				}

				if (n > 0)
				{
					for (int t < 4)
					{
						let tm = mTimer[t];
						if (!tm.enable || tm.cascade) continue;
						uint64 prescale = (uint64)sTimerMask[tm.frequency] + 1;
						int sh = sTimerShift[tm.frequency];
						uint64 boundaries = ((clk + n + prescale - 1) >> sh) - ((clk + prescale - 1) >> sh);
						tm.period += (uint32)boundaries;
					}
					uint32 irqSteps = n < 2 ? n : 2;
					for (uint32 c < irqSteps) StepIRQ();
					mClockCount += n;
					remaining -= n;
					continue;
				}
			}

			StepIRQ();
			TimerRun(0); TimerRun(1); TimerRun(2); TimerRun(3);
			TimerReloadLatch(0); TimerReloadLatch(1); TimerReloadLatch(2); TimerReloadLatch(3);
			if (mTimerLatched)
			{
				TimerStepLatch(0); TimerStepLatch(1); TimerStepLatch(2); TimerStepLatch(3);
				mTimerLatched = false;
			}
			mClockCount++;
			remaining--;
		}

		mThread.Step(clocks);
		if (mGba.mDisplay.mThread.mClock < mThread.mClock) mThread.Synchronize(mGba.mDisplay.mThread);
		if (mGba.mPlayer.mThread.mClock < mThread.mClock) mThread.Synchronize(mGba.mPlayer.mThread);

		// occasionally perform a full sync in case CPU has not recently interacted with some component
		mStepCounter += clocks;
		if (mStepCounter >= 1024)
		{
			mThread.Synchronize();
			mStepCounter = 0;
		}
	}

	// ---- bus.cpp ---------------------------------------------------------------------------

	protected override void Sleep()
	{
		if (DmaIdle || !DmaStep())
		{
			mIrq = mIrqSynchronizer;
			PrefetchStep(1);
		}
	}

	public static bool sTraceIo;
	bool[2048] mIoSeen;

	void TraceIo(bool write, uint32 address, uint32 word)
	{
		if (!sTraceIo || R(15) < 0x4000) return;
		int idx = (int)((address & 0x3ff) * 2 + (write ? 1 : 0));
		if (mIoSeen[idx]) return;
		mIoSeen[idx] = true;
		Console.WriteLine($"first {(write ? "W" : "R")} {address:X8} value={word:X} pc={R(15):X8} frame={mGba.mFrames}");
	}

	uint32 GetBus(uint32 mode, uint32 address, bool isDMA)
	{
		var address;
		mRomAccess = false;
		uint32 word = mMdr;
		if (mMemBiosSwap && address < 0x0400'0000) address ^= 0x0200'0000;
		switch (address >> 24)
		{
		case 0x00, 0x01:
			PrefetchStep(1);
			word = mGba.mBios.Read(mode, address);
		case 0x02:
			if (mMemEwram) word = ReadEWRAM(mode, address);
			else word = ReadIWRAM(mode, address);
		case 0x03: word = ReadIWRAM(mode, address);
		case 0x04:
			PrefetchStep(1);
			if ((address & 0xffff'fc00) == 0x0400'0000) { word = IoBus.Read(mGba.mBus.mIo[address & 0x3ff], mode, address); TraceIo(false, address, word); }
			else if ((address & 0xff00'fffc) == 0x0400'0800) word = IoBus.Read(this, mode, 0x0400'0800 | (address & 3));
		case 0x05: word = ReadPRAM(mode, address);
		case 0x06: word = ReadVRAM(mode, address);
		case 0x07: word = ReadOAM(mode, address);
		case 0x08, 0x09, 0x0a, 0x0b, 0x0c, 0x0d:
			mBurstActive = CheckBurst(mode, isDMA);
			mRomAccess = true;
			if ((mode & Prefetch) != 0)
			{
				if ((address & 0x1fffe) != 0 && mWaitPrefetch && address == mPrefetchAddr && (!PrefetchEmpty || mPrefetchAhead))
				{
					PrefetchStep(1);
					word = PrefetchRead();
					if ((mode & Word) != 0)
						word |= (uint32)PrefetchRead() << 16;
					else
						word |= word << 16;
				}
				else
				{
					if ((mode & Word) != 0) address &= ~3U; // prevents misaligned PC from reading incorrect values
					PrefetchSync(mode, address);
					word = ReadROM(mode, address);
				}
			}
			else
			{
				if (isDMA) mDmaRomBurst = true;
				PrefetchReset();
				word = ReadROM(mode, address);
			}
		case 0x0e, 0x0f:
			PrefetchReset();
			StepCycles(WaitCartridge(address, false));
			word = mGba.mCart.ReadBackup(address);
			word |= word << 8;
			word |= word << 16;
		default:
			PrefetchStep(1);
		}

		mMdr = word;
		if ((mode & Word) != 0) address &= ~3U;
		if ((mode & Half) != 0) address &= ~1U;
		return word >> (int)(8 * (address & 3));
	}

	protected override uint32 Get(uint32 mode, uint32 address)
	{
		DmaRunPending();
		mIrq = mIrqSynchronizer;
		uint32 word = GetBus(mode, address, false);
		if (!mRomAccess) mGba.mCart.mMromBurst = false;
		return word;
	}

	uint32 GetDMA(uint32 mode, uint32 address) => GetBus(mode, address, true);

	void SetBus(uint32 mode, uint32 address, uint32 word, bool isDMA)
	{
		var address;
		var word;
		mRomAccess = false;
		if (mMemBiosSwap && address < 0x0400'0000) address ^= 0x0200'0000;
		mMdr = word;
		switch (address >> 24)
		{
		case 0x00, 0x01:
			PrefetchStep(1);
			mGba.mBios.Write(mode, address, word);
		case 0x02:
			if (mMemEwram) WriteEWRAM(mode, address, word);
			else WriteIWRAM(mode, address, word);
		case 0x03: WriteIWRAM(mode, address, word);
		case 0x04:
			PrefetchStep(1);
			if ((address & 0xffff'fc00) == 0x0400'0000) { TraceIo(true, address, word); IoBus.Write(mGba.mBus.mIo[address & 0x3ff], mode, address, word); }
			else if ((address & 0xff00'fffc) == 0x0400'0800) IoBus.Write(this, mode, 0x0400'0800 | (address & 3), word);
		case 0x05: WritePRAM(mode, address, word);
		case 0x06: WriteVRAM(mode, address, word);
		case 0x07: WriteOAM(mode, address, word);
		case 0x08, 0x09, 0x0a, 0x0b, 0x0c, 0x0d:
			mBurstActive = CheckBurst(mode, isDMA);
			mRomAccess = true;
			if (isDMA) mDmaRomBurst = true;
			PrefetchReset();
			WriteROM(mode, address, word);
		case 0x0e, 0x0f:
			PrefetchReset();
			StepCycles(WaitCartridge(address, false));
			if ((mode & Word) != 0) word >>= (int)(8 * (address & 3));
			if ((mode & Half) != 0) word >>= (int)(8 * (address & 1));
			mGba.mCart.WriteBackup(address, (uint8)word);
		default:
			PrefetchStep(1);
		}
	}

	protected override void Set(uint32 mode, uint32 address, uint32 word)
	{
		DmaRunPending();
		mIrq = mIrqSynchronizer;
		SetBus(mode, address, word, false);
		if (!mRomAccess) mGba.mCart.mMromBurst = false;
	}

	void SetDMA(uint32 mode, uint32 address, uint32 word) { SetBus(mode, address, word, true); }

	protected override void Lock()
	{
		DmaRunPending();
		mBusLocked = true;
	}

	protected override void Unlock()
	{
		mBusLocked = false;
	}

	static readonly uint32[4] sTimings = .(5, 4, 3, 9);

	uint32 WaitCartridge(uint32 address, bool sequential)
	{
		uint32 n = sTimings[mWaitNwait[(address >> 25) & 3]];
		uint32 s = mWaitSwait[(address >> 25) & 3] ? 1U : 0U;
		switch (address & 0x0e00'0000)
		{
		case 0x0800'0000: s = s != 0 ? 2U : 3U;
		case 0x0a00'0000: s = s != 0 ? 2U : 5U;
		case 0x0c00'0000: s = s != 0 ? 2U : 9U;
		case 0x0e00'0000: s = n;
		}
		return sequential ? s : n;
	}

	bool CheckBurst(uint32 mode, bool isDMA)
	{
		// check whether burst transfer is in progress
		if (!mGba.mCart.mMromBurst) return false;
		if (isDMA) return mDmaRomBurst;
		return !mNonsequential;
	}

	// ---- memory.cpp ------------------------------------------------------------------------

	uint32 ReadIWRAM(uint32 mode, uint32 address)
	{
		var address;
		PrefetchStep(1);
		if ((mode & Word) != 0)
		{
			address &= 0x7ffc;
			mIwramBus = mIwram[address + 0] | ((uint32)mIwram[address + 1] << 8) | ((uint32)mIwram[address + 2] << 16) | ((uint32)mIwram[address + 3] << 24);
		}
		else if ((mode & Half) != 0)
		{
			address &= 0x7ffe;
			uint32 half = mIwram[address + 0] | ((uint32)mIwram[address + 1] << 8);
			if ((address & 2) != 0)
				mIwramBus = (mIwramBus & 0x0000ffff) | (half << 16);
			else
				mIwramBus = (mIwramBus & 0xffff0000) | half;
		}
		else
		{
			address &= 0x7fff;
			int shift = (int)((address & 3) * 8);
			mIwramBus = (mIwramBus & ~(0xffU << shift)) | ((uint32)mIwram[address] << shift);
		}
		return mIwramBus;
	}

	void WriteIWRAM(uint32 mode, uint32 address, uint32 word)
	{
		var address;
		PrefetchStep(1);
		if ((mode & Word) != 0)
		{
			address &= 0x7ffc;
			mIwramBus = word;
			mIwram[address + 0] = (uint8)(word >> 0);
			mIwram[address + 1] = (uint8)(word >> 8);
			mIwram[address + 2] = (uint8)(word >> 16);
			mIwram[address + 3] = (uint8)(word >> 24);
			return;
		}
		else if ((mode & Half) != 0)
		{
			address &= 0x7ffe;
			if ((address & 2) != 0)
				mIwramBus = (mIwramBus & 0x0000ffff) | ((word & 0xffff) << 16);
			else
				mIwramBus = (mIwramBus & 0xffff0000) | (word & 0xffff);
			mIwram[address + 0] = (uint8)(word >> 0);
			mIwram[address + 1] = (uint8)(word >> 8);
		}
		else
		{
			address &= 0x7fff;
			int shift = (int)((address & 3) * 8);
			mIwramBus = (mIwramBus & ~(0xffU << shift)) | ((word & 0xff) << shift);
			mIwram[address] = (uint8)word;
		}
	}

	uint32 ReadEWRAM(uint32 mode, uint32 address)
	{
		var address;
		if ((mode & Word) != 0)
			return (uint32)(uint16)ReadEWRAM(Half, address & ~2U) | ((uint32)(uint16)ReadEWRAM(Half, address | 2) << 16);
		PrefetchStep(16 - mMemEwramWait);
		address &= 0x3ffff;
		uint32 half = mEwram[address & ~1U] | ((uint32)mEwram[address | 1] << 8);
		return half | (half << 16);
	}

	void WriteEWRAM(uint32 mode, uint32 address, uint32 word)
	{
		var address;
		if ((mode & Word) != 0)
		{
			WriteEWRAM(Half, address & ~2U, word >> 0);
			WriteEWRAM(Half, address | 2, word >> 16);
			return;
		}
		PrefetchStep(16 - mMemEwramWait);
		address &= 0x3ffff;
		if ((mode & Half) != 0)
		{
			mEwram[address & ~1U] = (uint8)(word >> 0);
			mEwram[address | 1] = (uint8)(word >> 8);
		}
		else
		{
			mEwram[address & 0x3ffff] = (uint8)word;
		}
	}

	uint32 ReadPRAM(uint32 mode, uint32 address)
	{
		if ((mode & Word) != 0)
			return (uint32)(uint16)ReadPRAM(Half, address & ~2U) | ((uint32)(uint16)ReadPRAM(Half, address | 2) << 16);
		// stall until PPU is no longer accessing PRAM (minimum 1 cycle)
		repeat
		{
			PrefetchStep(1);
			mThread.Synchronize(mGba.mPpu.mThread);
		} while (mGba.mPpu.PramContention());
		uint32 half = mGba.mPpu.ReadPRAM(mode, address);
		return half | (half << 16);
	}

	void WritePRAM(uint32 mode, uint32 address, uint32 word)
	{
		if ((mode & Word) != 0)
		{
			WritePRAM(Half, address & ~2U, word >> 0);
			WritePRAM(Half, address | 2, word >> 16);
			return;
		}
		repeat
		{
			PrefetchStep(1);
			mThread.Synchronize(mGba.mPpu.mThread);
		} while (mGba.mPpu.PramContention());
		mGba.mPpu.WritePRAM(mode, address, (uint16)word);
	}

	uint32 ReadVRAM(uint32 mode, uint32 address)
	{
		if ((mode & Word) != 0)
			return (uint32)(uint16)ReadVRAM(Half, address & ~2U) | ((uint32)(uint16)ReadVRAM(Half, address | 2) << 16);
		repeat
		{
			PrefetchStep(1);
			mThread.Synchronize(mGba.mPpu.mThread);
		} while (mGba.mPpu.VramContention(address));
		uint32 half = mGba.mPpu.ReadVRAM(mode, address);
		return half | (half << 16);
	}

	void WriteVRAM(uint32 mode, uint32 address, uint32 word)
	{
		if ((mode & Word) != 0)
		{
			WriteVRAM(Half, address & ~2U, word >> 0);
			WriteVRAM(Half, address | 2, word >> 16);
			return;
		}
		repeat
		{
			PrefetchStep(1);
			mThread.Synchronize(mGba.mPpu.mThread);
		} while (mGba.mPpu.VramContention(address));
		mGba.mPpu.WriteVRAM(mode, address, (uint16)word);
	}

	uint32 ReadOAM(uint32 mode, uint32 address)
	{
		repeat
		{
			PrefetchStep(1);
			mThread.Synchronize(mGba.mPpu.mThread);
		} while (mGba.mPpu.OamContention());
		return mGba.mPpu.ReadOAM(mode, address);
	}

	void WriteOAM(uint32 mode, uint32 address, uint32 word)
	{
		repeat
		{
			PrefetchStep(1);
			mThread.Synchronize(mGba.mPpu.mThread);
		} while (mGba.mPpu.OamContention());
		mGba.mPpu.WriteOAM(mode, address, word);
	}

	uint32 ReadROM(uint32 mode, uint32 address)
	{
		if ((mode & Word) != 0)
		{
			uint32 word = 0;
			word |= (uint32)(uint16)ReadROM(Half, address & ~2U) << 0;
			word |= (uint32)(uint16)ReadROM(Half, address | 2) << 16;
			return word;
		}
		if (!mBurstActive) mGba.mCart.StartBurst(address);
		StepCycles(WaitCartridge(address, mBurstActive));
		uint32 half = mGba.mCart.ReadRom(address, false);
		mBurstActive = true;
		return half | (half << 16);
	}

	void WriteROM(uint32 mode, uint32 address, uint32 word)
	{
		if ((mode & Word) != 0)
		{
			WriteROM(Half, address & ~2U, word >> 0);
			WriteROM(Half, address | 2, word >> 16);
			return;
		}
		if (!mBurstActive) mGba.mCart.StartBurst(address);
		StepCycles(WaitCartridge(address, mBurstActive));
		mGba.mCart.WriteRom(address, (uint16)word);
		mBurstActive = true;
	}

	// ---- prefetch.cpp ----------------------------------------------------------------------

	void PrefetchSync(uint32 mode, uint32 address)
	{
		if (mPrefetchWait == 1) StepCycles(1);
		uint32 size = (mode & Word) != 0 ? 4U : 2U;
		mPrefetchStopped = false;
		mPrefetchAhead = false;
		mPrefetchAddr = address + size;
		mPrefetchLoad = address + size;
		mPrefetchWait = (int32)WaitCartridge(mPrefetchLoad, true);
	}

	void PrefetchStep(uint32 clocks)
	{
		var clocks;
		StepCycles(clocks);
		if (!mWaitPrefetch || mPrefetchStopped) return;
		while (clocks-- != 0)
		{
			if (PrefetchFull)
			{
				mPrefetchStopped = true;
				mPrefetchAhead = false;
				break;
			}
			mPrefetchAhead = true;
			if (--mPrefetchWait != 0) continue;
			if ((mPrefetchLoad & 0x1fffe) != 0)
			{
				mGba.mCart.StartBurst(mPrefetchLoad); // todo (ares): only start burst when necessary
				mPrefetchSlot[(mPrefetchLoad >> 1) & 7] = mGba.mCart.ReadRom(mPrefetchLoad, false);
				mPrefetchLoad += 2;
			}
			mPrefetchWait = (int32)WaitCartridge(mPrefetchLoad, true);
		}
	}

	void PrefetchReset()
	{
		if (mPrefetchWait == 1) StepCycles(1);
		mPrefetchStopped = true;
		mPrefetchAhead = false;
		mPrefetchWait = 0;
		mPrefetchAddr = 0;
		mPrefetchLoad = 0;
	}

	uint16 PrefetchRead()
	{
		if (mPrefetchStopped && PrefetchEmpty)
		{
			mPrefetchStopped = false;
			mPrefetchWait = (int32)WaitCartridge(mPrefetchLoad, false);
		}
		if (PrefetchEmpty) PrefetchStep((uint32)mPrefetchWait);
		uint16 word = mPrefetchSlot[(mPrefetchAddr >> 1) & 7];
		mPrefetchAddr += 2;
		return word;
	}

	// ---- dma.cpp ---------------------------------------------------------------------------

	bool ChannelReady(DmaChannel c) => c.active && c.waiting == 0;

	// returns true if DMA is currently active
	bool DmaStep()
	{
		if (!mDmaActive)
		{
			// DMA cannot start if bus is locked
			if (mBusLocked) return false;

			// check if DMA is ready
			if (ChannelReady(mDmaChannel[0]) || ChannelReady(mDmaChannel[1]) || ChannelReady(mDmaChannel[2]) || ChannelReady(mDmaChannel[3]))
			{
				// transfer control of bus from CPU to DMA
				mDmaActive = true;
				mNonsequential = true;
				PrefetchStep(1);
				return true;
			}
			return false;
		}

		// run write transaction, if read has finished prior
		if (mDmaWriteCycle) { ChannelWrite(mDmaChannel[mDmaActiveChannel]); return true; }

		// run read transaction
		if (ChannelReady(mDmaChannel[0])) { ChannelRead(mDmaChannel[0]); return true; }
		if (ChannelReady(mDmaChannel[1])) { ChannelRead(mDmaChannel[1]); return true; }
		if (ChannelReady(mDmaChannel[2])) { ChannelRead(mDmaChannel[2]); return true; }
		if (ChannelReady(mDmaChannel[3])) { ChannelRead(mDmaChannel[3]); return true; }

		// DMA has finished - hand bus control back to CPU
		PrefetchStep(1);
		mDmaRomBurst = false;
		mDmaActiveChannel = 0; // assign burst to a channel that cannot access ROM
		mDmaActive = false;
		return false;
	}

	bool DmaIdle => !mDmaActive && !mDmaChannel[0].active && !mDmaChannel[1].active && !mDmaChannel[2].active && !mDmaChannel[3].active;

	void DmaRunPending()
	{
		if (DmaIdle) return; // nothing can run, and nothing below would step the system
		mDmaStallingCPU = true;
		while (DmaStep()) {}
		mDmaStallingCPU = false;
	}

	void ChannelRead(DmaChannel c)
	{
		uint32 seek = c.size ? 4U : 2U;
		uint32 mode = c.size ? Word : Half;
		if (mDmaActiveChannel != c.id)
		{
			// channel has switched - new burst transfer must be started
			mDmaRomBurst = false;
			mDmaActiveChannel = c.id;
		}

		if (c.latchSource.Value < 0x0200'0000)
		{
			PrefetchStep(1); // cannot access BIOS
		}
		else
		{
			uint32 addr = c.latchSource.Value;
			if ((mode & Word) != 0) addr &= ~3U;
			if ((mode & Half) != 0) addr &= ~1U;
			c.latchData = GetDMA(mode, addr);
			if ((mode & Half) != 0)
			{
				c.latchData &= 0xffff;
				c.latchData |= c.latchData << 16;
			}
		}

		switch (c.sourceMode)
		{
		case 0: c.latchSource.data += seek;
		case 1: c.latchSource.data -= seek;
		}
		mDmaWriteCycle = true;
	}

	void ChannelWrite(DmaChannel c)
	{
		uint32 seek = c.size ? 4U : 2U;
		uint32 mode = c.size ? Word : Half;

		if (c.latchTarget.Value < 0x0200'0000)
		{
			PrefetchStep(1); // cannot access BIOS
		}
		else
		{
			uint32 addr = c.latchTarget.Value;
			if ((mode & Word) != 0) addr &= ~3U;
			if ((mode & Half) != 0) addr &= ~1U;
			SetDMA(mode, addr, c.latchData >> (int)((addr & 2) * 8));
		}

		switch (c.targetMode)
		{
		case 0: c.latchTarget.data += seek;
		case 1: c.latchTarget.data -= seek;
		case 3: c.latchTarget.data += seek;
		}

		c.latchLength.data--;
		if (c.latchLength.Value == 0)
		{
			c.active = false;
			if (c.targetMode == 3) c.latchTarget.data = c.target.data;
			if (!c.repeating || c.timingMode == 0)
				c.enable = false;
			else
				c.latchLength.data = c.length.data;
		}

		mDmaWriteCycle = false;
		if (c.irq) SetInterruptFlag(InterruptBits.DMA0 << (int)c.id);
		if (c.drq && c.id == 3) SetInterruptFlag(InterruptBits.Cartridge);
	}

	public void DmaVblank()
	{
		for (let c in mDmaChannel)
			if (c.enable && c.timingMode == 1) c.active = true;
	}

	public void DmaHblank()
	{
		for (let c in mDmaChannel)
			if (c.enable && c.timingMode == 2) c.active = true;
	}

	public void DmaHDMA()
	{
		let c = mDmaChannel[3];
		if (c.enable && c.timingMode == 3) c.active = true;
	}

	// ---- timer.cpp -------------------------------------------------------------------------

	void TimerStepLatch(int n)
	{
		let t = mTimer[n];
		if ((t.latchReloadFlags & 1) != 0)
		{
			t.reload = (t.reload & 0xff00) | (t.latchReload & 0x00ff);
			t.latchReloadFlags &= ~1U;
		}
		if ((t.latchReloadFlags & 2) != 0)
		{
			t.reload = (t.reload & 0x00ff) | (t.latchReload & 0xff00);
			t.latchReloadFlags &= ~2U;
		}
		if (t.latchControlFlag)
		{
			bool wasEnabled = t.enable;
			t.frequency = t.latchControl & 3;
			t.irq = ((t.latchControl >> 6) & 1) != 0;
			t.enable = ((t.latchControl >> 7) & 1) != 0;
			if (t.id != 0) t.cascade = ((t.latchControl >> 2) & 1) != 0;
			if (!wasEnabled && t.enable) // 0->1 transition
				t.pending = true;
			t.latchControlFlag = false;
		}
	}

	void TimerReloadLatch(int n)
	{
		let t = mTimer[n];
		if (t.pending)
		{
			t.period = t.reload;
			t.pending = false;
		}
	}

	static readonly uint32[4] sTimerMask = .(0, 63, 255, 1023);

	void TimerRun(int n)
	{
		let t = mTimer[n];
		if (!t.enable || t.cascade) return;
		if ((mClockCount & sTimerMask[t.frequency]) == 0) TimerStep(n);
	}

	void TimerStep(int n)
	{
		let t = mTimer[n];
		t.period = (t.period + 1) & 0xffff;
		if (t.period == 0)
		{
			t.period = t.reload;
			if (t.irq) SetInterruptFlag(InterruptBits.Timer0 << n);
			if (mGba.mApu.mFifo[0].mTimer == (uint32)n) RunFIFO(0);
			if (mGba.mApu.mFifo[1].mTimer == (uint32)n) RunFIFO(1);
			if (n < 3 && mTimer[n + 1].enable && mTimer[n + 1].cascade)
				TimerStep(n + 1);
		}
	}

	void RunFIFO(int n)
	{
		mThread.Synchronize(mGba.mApu.mThread);
		mGba.mApu.mFifo[n].Read();
		if (mGba.mApu.mFifo[n].Size > 3) return;
		let channel = mDmaChannel[1 + n];
		if (channel.enable && channel.timingMode == 3)
		{
			channel.active = true;
			channel.waiting = 2;
			channel.targetMode = 2;
			channel.size = true;
			channel.latchLength.data = 4;
		}
	}

	// ---- keypad.cpp ------------------------------------------------------------------------

	public void KeypadRun()
	{
		let k = mGba.mKeys;
		bool[10] lookup = .(k.a, k.b, k.select, k.start, k.rightLatch, k.leftLatch, k.upLatch, k.downLatch, k.r, k.l);

		mKeyConditionMet = mKeyCondition; // 0 = OR, 1 = AND
		for (int index < 10)
		{
			if (lookup[index] != mKeyStates[index]) mKeyIrq = false; // force IRQ line low temporarily when key state changes
			mKeyStates[index] = lookup[index];
			if (!mKeyFlag[index]) continue;
			bool input = lookup[index];
			if (!mKeyCondition) mKeyConditionMet |= input;
			if (mKeyCondition) mKeyConditionMet &= input;
		}

		bool irqPrev = mKeyIrq;
		mKeyIrq = mKeyConditionMet && mKeyEnable;
		if (mKeyIrq && !irqPrev) SetInterruptFlag(InterruptBits.Keypad);
	}

	// ---- io.cpp ----------------------------------------------------------------------------

	static uint32 B(bool v, int shift) => v ? (1U << shift) : 0U;

	public uint8 ReadIO(uint32 address)
	{
		switch (address)
		{
		// DMA0CNT_L, DMA1CNT_L, DMA2CNT_L, DMA3CNT_L
		case 0x0400'00b8, 0x0400'00c4, 0x0400'00d0, 0x0400'00dc: return 0x00;
		case 0x0400'00b9, 0x0400'00c5, 0x0400'00d1, 0x0400'00dd: return 0x00;

		// DMA0CNT_H, DMA1CNT_H, DMA2CNT_H, DMA3CNT_H
		case 0x0400'00ba, 0x0400'00c6, 0x0400'00d2, 0x0400'00de:
			{
				let c = mDmaChannel[(address / 12) & 3];
				return (uint8)((c.targetMode << 5) | ((c.sourceMode & 1) << 7));
			}
		case 0x0400'00bb, 0x0400'00c7, 0x0400'00d3, 0x0400'00df:
			{
				let c = mDmaChannel[(address / 12) & 3];
				return (uint8)(((c.sourceMode >> 1) & 1) | B(c.repeating, 1) | B(c.size, 2) | B(c.drq, 3) | (c.timingMode << 4) | B(c.irq, 6) | B(c.enable, 7));
			}

		// TM0CNT_L ... TM3CNT_L
		case 0x0400'0100, 0x0400'0104, 0x0400'0108, 0x0400'010c: return (uint8)(mTimer[(address >> 2) & 3].period >> 0);
		case 0x0400'0101, 0x0400'0105, 0x0400'0109, 0x0400'010d: return (uint8)(mTimer[(address >> 2) & 3].period >> 8);

		// TM0CNT_H ... TM3CNT_H
		case 0x0400'0102, 0x0400'0106, 0x0400'010a, 0x0400'010e:
			{
				let t = mTimer[(address >> 2) & 3];
				return (uint8)((t.frequency << 0) | B(t.cascade, 2) | B(t.irq, 6) | B(t.enable, 7));
			}
		case 0x0400'0103, 0x0400'0107, 0x0400'010b, 0x0400'010f: return 0;

		// SIOMULTI0 (SIODATA32_L), SIOMULTI1 (SIODATA32_H), SIOMULTI2, SIOMULTI3
		case 0x0400'0120, 0x0400'0122, 0x0400'0124, 0x0400'0126: return (uint8)(mSerData[(address >> 1) & 3] >> 0);
		case 0x0400'0121, 0x0400'0123, 0x0400'0125, 0x0400'0127: return (uint8)(mSerData[(address >> 1) & 3] >> 8);

		// SIOCNT
		case 0x0400'0128:
			return (uint8)(B(mSerShiftClockSelect, 0) | B(mSerShiftClockFrequency, 1) | B(mSerTransferEnableReceive, 2)
				| B(mSerTransferEnableSend, 3) | B(mSerStartBit, 7));
		case 0x0400'0129:
			return (uint8)((mSerUartFlags << 0) | (mSerMode << 4) | B(mSerIrqEnable, 6));

		// SIOMLT_SEND (SIODATA8)
		case 0x0400'012a: return (uint8)(mSerDataMulti >> 0);
		case 0x0400'012b: return (uint8)(mSerDataMulti >> 8); // upper 8 bits are always readable, but only used in multiplayer mode

		// KEYINPUT
		case 0x0400'0130:
			{
				mGba.PollControls();
				let k = mGba.mKeys;
				uint32 result = 0;
				result |= B(!k.a, 0) | B(!k.b, 1) | B(!k.select, 2) | B(!k.start, 3);
				// screen rotation is a frontend feature in ares; 0 degrees only here
				result |= B(!k.rightLatch, 4) | B(!k.leftLatch, 5) | B(!k.upLatch, 6) | B(!k.downLatch, 7);
				return (uint8)result;
			}
		case 0x0400'0131:
			{
				mGba.PollControls();
				let k = mGba.mKeys;
				return (uint8)(B(!k.r, 0) | B(!k.l, 1));
			}

		// KEYCNT
		case 0x0400'0132:
			{
				uint32 r = 0;
				for (int i < 8) r |= B(mKeyFlag[i], i);
				return (uint8)r;
			}
		case 0x0400'0133:
			return (uint8)(B(mKeyFlag[8], 0) | B(mKeyFlag[9], 1) | B(mKeyEnable, 6) | B(mKeyCondition, 7));

		// RCNT
		case 0x0400'0134:
			return (uint8)(B(mJoySc, 0) | B(mJoySd, 1) | B(mJoySi, 2) | B(mJoySo, 3) | B(mJoyScMode, 4) | B(mJoySdMode, 5)
				| B(mJoySiMode, 6) | B(mJoySoMode, 7));
		case 0x0400'0135:
			return (uint8)(B(mJoySiIRQEnable, 0) | (mJoyMode << 6));

		// zero
		case 0x0400'0136: return 0;
		case 0x0400'0137: return 0;

		// JOYCNT
		case 0x0400'0140:
			return (uint8)(B(mJoyResetSignal, 0) | B(mJoyReceiveComplete, 1) | B(mJoySendComplete, 2) | B(mJoyResetIRQEnable, 6));
		case 0x0400'0141: return 0;
		case 0x0400'0142: return 0;
		case 0x0400'0143: return 0;

		// JOY_RECV_L, JOY_RECV_H
		case 0x0400'0150: return (uint8)(mJoyReceive >> 0);
		case 0x0400'0151: return (uint8)(mJoyReceive >> 8);
		case 0x0400'0152: return (uint8)(mJoyReceive >> 16);
		case 0x0400'0153: return (uint8)(mJoyReceive >> 24);

		// JOY_TRANS_L, JOY_TRANS_H
		case 0x0400'0154: return (uint8)(mJoyTransmit >> 0);
		case 0x0400'0155: return (uint8)(mJoyTransmit >> 8);
		case 0x0400'0156: return (uint8)(mJoyTransmit >> 16);
		case 0x0400'0157: return (uint8)(mJoyTransmit >> 24);

		// JOYSTAT
		case 0x0400'0158:
			return (uint8)(B(mJoyReceiveFlag, 1) | B(mJoySendFlag, 3) | (mJoyGeneralFlag << 4));
		case 0x0400'0159: return 0;
		case 0x0400'015a: return 0;
		case 0x0400'015b: return 0;

		// IE
		case 0x0400'0200: return (uint8)(mIrqEnable[0] >> 0);
		case 0x0400'0201: return (uint8)(mIrqEnable[0] >> 8);

		// IF
		case 0x0400'0202: return (uint8)(mIrqFlag[0] >> 0);
		case 0x0400'0203: return (uint8)(mIrqFlag[0] >> 8);

		// WAITCNT
		case 0x0400'0204:
			return (uint8)((mWaitNwait[3] << 0) | (mWaitNwait[0] << 2) | B(mWaitSwait[0], 4) | (mWaitNwait[1] << 5) | B(mWaitSwait[1], 7));
		case 0x0400'0205:
			return (uint8)((mWaitNwait[2] << 0) | B(mWaitSwait[2], 2) | (mWaitPhi << 3) | B(mWaitPrefetch, 6) | B(mWaitGameType, 7));

		// zero
		case 0x0400'0206: return 0;
		case 0x0400'0207: return 0;

		// IME
		case 0x0400'0208: return mIrqIme[0] ? 1 : 0;
		case 0x0400'0209: return 0;

		// zero
		case 0x0400'020a: return 0;
		case 0x0400'020b: return 0;

		// POSTFLG + HALTCNT
		case 0x0400'0300: return mBooted ? 1 : 0;
		case 0x0400'0301: return 0;

		// zero
		case 0x0400'0302: return 0;
		case 0x0400'0303: return 0;

		// MEMCNT_L
		case 0x0400'0800:
			return (uint8)(B(mMemBiosSwap, 0) | (mMemUnknown1 << 1) | B(mMemCgbBootRomDisable, 3) | B(mMemEwram, 5));
		case 0x0400'0801: return 0;

		// MEMCNT_H
		case 0x0400'0802: return 0;
		case 0x0400'0803:
			return (uint8)((mMemEwramWait << 0) | (mMemUnknown2 << 4));
		}

		return (uint8)(mMdr >> (int)(8 * (address & 3)));
	}

	public static bool sTraceTimer;
	static int sTraceTimerCount;

	public void WriteIO(uint32 address, uint8 data)
	{
		if (sTraceTimer && address >= 0x0400'010c && address <= 0x0400'010f && R(15) > 0x4000 && sTraceTimerCount < 3000)
		{
			sTraceTimerCount++;
			Console.WriteLine($"timer write {address:X8} = {data:X2} pc={R(15):X8} frame={mGba.mFrames} clock={mClockCount}");
		}
		switch (address)
		{
		// DMA0SAD ... DMA3SAD
		case 0x0400'00b0, 0x0400'00bc, 0x0400'00c8, 0x0400'00d4: SetByte(ref mDmaChannel[(address / 12) & 3].source.data, 0, data);
		case 0x0400'00b1, 0x0400'00bd, 0x0400'00c9, 0x0400'00d5: SetByte(ref mDmaChannel[(address / 12) & 3].source.data, 1, data);
		case 0x0400'00b2, 0x0400'00be, 0x0400'00ca, 0x0400'00d6: SetByte(ref mDmaChannel[(address / 12) & 3].source.data, 2, data);
		case 0x0400'00b3, 0x0400'00bf, 0x0400'00cb, 0x0400'00d7: SetByte(ref mDmaChannel[(address / 12) & 3].source.data, 3, data);

		// DMA0DAD ... DMA3DAD
		case 0x0400'00b4, 0x0400'00c0, 0x0400'00cc, 0x0400'00d8: SetByte(ref mDmaChannel[(address / 12) & 3].target.data, 0, data);
		case 0x0400'00b5, 0x0400'00c1, 0x0400'00cd, 0x0400'00d9: SetByte(ref mDmaChannel[(address / 12) & 3].target.data, 1, data);
		case 0x0400'00b6, 0x0400'00c2, 0x0400'00ce, 0x0400'00da: SetByte(ref mDmaChannel[(address / 12) & 3].target.data, 2, data);
		case 0x0400'00b7, 0x0400'00c3, 0x0400'00cf, 0x0400'00db: SetByte(ref mDmaChannel[(address / 12) & 3].target.data, 3, data);

		// DMA0CNT_L ... DMA3CNT_L
		case 0x0400'00b8, 0x0400'00c4, 0x0400'00d0, 0x0400'00dc: SetByte(ref mDmaChannel[(address / 12) & 3].length.data, 0, data);
		case 0x0400'00b9, 0x0400'00c5, 0x0400'00d1, 0x0400'00dd: SetByte(ref mDmaChannel[(address / 12) & 3].length.data, 1, data);

		// DMA0CNT_H ... DMA3CNT_H
		case 0x0400'00ba, 0x0400'00c6, 0x0400'00d2, 0x0400'00de:
			{
				let c = mDmaChannel[(address / 12) & 3];
				c.targetMode = (uint32)((data >> 5) & 3);
				c.sourceMode = (c.sourceMode & ~1U) | (uint32)((data >> 7) & 1);
			}
		case 0x0400'00bb, 0x0400'00c7, 0x0400'00d3, 0x0400'00df:
			{
				var data;
				let c = mDmaChannel[(address / 12) & 3];
				bool enable = c.enable;
				if (address != 0x0400'00df) data &= ~(1 << 3); // gamepad DRQ valid for DMA3 only
				c.sourceMode = (c.sourceMode & ~2U) | (uint32)((data & 1) << 1);
				c.repeating = ((data >> 1) & 1) != 0;
				c.size = ((data >> 2) & 1) != 0;
				c.drq = ((data >> 3) & 1) != 0;
				c.timingMode = (uint32)((data >> 4) & 3);
				c.irq = ((data >> 6) & 1) != 0;
				c.enable = ((data >> 7) & 1) != 0;
				if (!enable && c.enable) // 0->1 transition
				{
					if (c.timingMode == 0)
					{
						c.active = true; // immediate transfer mode
						c.waiting = 2;
					}
					c.latchSource.data = c.source.data;
					c.latchTarget.data = c.target.data;
					c.latchLength.data = c.length.data;
				}
				else if (!c.enable)
				{
					c.active = false;
				}
			}

		// TM0CNT_L ... TM3CNT_L
		case 0x0400'0100, 0x0400'0104, 0x0400'0108, 0x0400'010c:
			{
				let t = mTimer[(address >> 2) & 3];
				t.latchReload = (t.latchReload & 0xff00) | data;
				t.latchReloadFlags |= 1;
				mTimerLatched = true;
			}
		case 0x0400'0101, 0x0400'0105, 0x0400'0109, 0x0400'010d:
			{
				let t = mTimer[(address >> 2) & 3];
				t.latchReload = (t.latchReload & 0x00ff) | ((uint32)data << 8);
				t.latchReloadFlags |= 2;
				mTimerLatched = true;
			}
		// TM0CNT_H ... TM3CNT_H
		case 0x0400'0102, 0x0400'0106, 0x0400'010a, 0x0400'010e:
			{
				let t = mTimer[(address >> 2) & 3];
				t.latchControl = data;
				t.latchControlFlag = true;
				mTimerLatched = true;
			}
		case 0x0400'0103, 0x0400'0107, 0x0400'010b, 0x0400'010f: return;

		// SIOMULTI0 (SIODATA32_L), SIOMULTI1 (SIODATA32_H), SIOMULTI2, SIOMULTI3
		case 0x0400'0120, 0x0400'0122, 0x0400'0124, 0x0400'0126:
			mSerData[(address >> 1) & 3] = (mSerData[(address >> 1) & 3] & 0xff00) | data;
		case 0x0400'0121, 0x0400'0123, 0x0400'0125, 0x0400'0127:
			mSerData[(address >> 1) & 3] = (mSerData[(address >> 1) & 3] & 0x00ff) | ((uint32)data << 8);

		// SIOCNT
		case 0x0400'0128:
			mSerShiftClockSelect = (data & 1) != 0;
			mSerShiftClockFrequency = ((data >> 1) & 1) != 0;
			mSerTransferEnableReceive = ((data >> 2) & 1) != 0;
			mSerTransferEnableSend = ((data >> 3) & 1) != 0;
			mSerStartBit = ((data >> 7) & 1) != 0;
		case 0x0400'0129:
			mSerUartFlags = (uint32)(data & 0xf);
			mSerMode = (uint32)((data >> 4) & 3);
			mSerIrqEnable = ((data >> 6) & 1) != 0;

		// SIOMLT_SEND (SIODATA8)
		case 0x0400'012a: mSerDataMulti = (mSerDataMulti & 0xff00) | data;
		case 0x0400'012b: mSerDataMulti = (mSerDataMulti & 0x00ff) | ((uint32)data << 8);

		// KEYCNT
		case 0x0400'0132:
			for (int i < 8) mKeyFlag[i] = ((data >> i) & 1) != 0;
		case 0x0400'0133:
			mKeyFlag[8] = (data & 1) != 0;
			mKeyFlag[9] = ((data >> 1) & 1) != 0;
			mKeyEnable = ((data >> 6) & 1) != 0;
			mKeyCondition = ((data >> 7) & 1) != 0;

		// RCNT
		case 0x0400'0134:
			mJoySc = (data & 1) != 0;
			mJoySd = ((data >> 1) & 1) != 0;
			mJoySi = ((data >> 2) & 1) != 0;
			mJoySo = ((data >> 3) & 1) != 0;
			mJoyScMode = ((data >> 4) & 1) != 0;
			mJoySdMode = ((data >> 5) & 1) != 0;
			mJoySiMode = ((data >> 6) & 1) != 0;
			mJoySoMode = ((data >> 7) & 1) != 0;
		case 0x0400'0135:
			mJoySiIRQEnable = (data & 1) != 0;
			mJoyMode = (uint32)((data >> 6) & 3);

		// JOYCNT
		case 0x0400'0140:
			mJoyResetSignal = mJoyResetSignal && (data & 1) == 0;
			mJoyReceiveComplete = mJoyReceiveComplete && ((data >> 1) & 1) == 0;
			mJoySendComplete = mJoySendComplete && ((data >> 2) & 1) == 0;
			mJoyResetIRQEnable = ((data >> 6) & 1) != 0;
		case 0x0400'0141: return;
		case 0x0400'0142: return;
		case 0x0400'0143: return;

		// JOY_RECV
		case 0x0400'0150: SetByte(ref mJoyReceive, 0, data);
		case 0x0400'0151: SetByte(ref mJoyReceive, 1, data);
		case 0x0400'0152: SetByte(ref mJoyReceive, 2, data);
		case 0x0400'0153: SetByte(ref mJoyReceive, 3, data);

		// JOY_TRANS
		case 0x0400'0154: SetByte(ref mJoyTransmit, 0, data);
		case 0x0400'0155: SetByte(ref mJoyTransmit, 1, data);
		case 0x0400'0156: SetByte(ref mJoyTransmit, 2, data);
		case 0x0400'0157: SetByte(ref mJoyTransmit, 3, data);

		// JOYSTAT
		case 0x0400'0158:
			mJoyReceiveFlag = ((data >> 1) & 1) != 0;
			mJoySendFlag = ((data >> 3) & 1) != 0;
			mJoyGeneralFlag = (uint32)((data >> 4) & 3);
		case 0x0400'0159: return;

		// IE
		case 0x0400'0200: mIrqEnable[1] = (mIrqEnable[1] & 0xff00) | data;
		case 0x0400'0201: mIrqEnable[1] = (mIrqEnable[1] & 0x00ff) | ((uint32)data << 8);

		// IF
		case 0x0400'0202: mIrqFlag[1] = (mIrqFlag[1] & ~0xffU) | ((mIrqFlag[1] & 0xff & ~(uint32)data));
		case 0x0400'0203: mIrqFlag[1] = (mIrqFlag[1] & ~0xff00U) | ((mIrqFlag[1] & 0xff00 & ~((uint32)data << 8)));

		// WAITCNT
		case 0x0400'0204:
			mWaitSwait[3] = (data & 1) != 0; // todo (ares): is this correct?
			mWaitNwait[3] = (uint32)(data & 3);
			mWaitNwait[0] = (uint32)((data >> 2) & 3);
			mWaitSwait[0] = ((data >> 4) & 1) != 0;
			mWaitNwait[1] = (uint32)((data >> 5) & 3);
			mWaitSwait[1] = ((data >> 7) & 1) != 0;
		case 0x0400'0205:
			mWaitNwait[2] = (uint32)(data & 3);
			mWaitSwait[2] = ((data >> 2) & 1) != 0;
			mWaitPhi = (uint32)((data >> 3) & 1);
			mWaitPrefetch = ((data >> 6) & 1) != 0;
			// wait.gameType is read-only

		// IME
		case 0x0400'0208: mIrqIme[1] = (data & 1) != 0;
		case 0x0400'0209: return;

		// POSTFLG, HALTCNT
		case 0x0400'0300:
			if ((data & 1) != 0) mBooted = true;
		case 0x0400'0301:
			if (R(15) < 0x0200'0000)
			{
				mHalted = ((data >> 7) & 1) == 0;
				mStopped = ((data >> 7) & 1) == 1;
			}

		// MEMCNT_L / MEMCNT_H
		case 0x0400'0800:
			mMemBiosSwap = (data & 1) != 0;
			mMemUnknown1 = (uint32)((data >> 1) & 3);
			mMemCgbBootRomDisable = ((data >> 3) & 1) != 0;
			mMemEwram = ((data >> 5) & 1) != 0;
		case 0x0400'0801: return;
		case 0x0400'0802: return;
		case 0x0400'0803:
			mMemEwramWait = (uint32)(data & 0xf);
			mMemUnknown2 = (uint32)(data >> 4);
		}
	}

	static void SetByte(ref uint32 word, int byteIndex, uint8 data)
	{
		int shift = byteIndex * 8;
		word = (word & ~(0xffU << shift)) | ((uint32)data << shift);
	}
}
