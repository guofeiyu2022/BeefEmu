// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
// Port of ares/ps1/system, ares/ps1/interrupt, ares/ps1/timer and ares/ps1/dma.
using System;
using System.Collections;

namespace BeefEmu.PS1;

class Ps1
{
	public Scheduler mSched = new .() ~ delete _;
	public Bus mBus;
	public MemoryControl mMemory;
	public RamBlock mBios = new .() ~ delete _;
	public Cpu mCpu;
	public Gpu mGpu;
	public Spu mSpu;
	public Mdec mMdec;
	public Disc mDisc;
	public Interrupt mInterrupt;
	public Peripheral mPeripheral;
	public Dma mDma;
	public Timer mTimer;
	public Unmapped mUnmapped = new .() ~ delete _;
	public ExpansionRegion mExpansion1 = new .() ~ delete _;
	public ExpansionRegion mExpansion2 = new .() ~ delete _;
	public ExpansionRegion mExpansion3 = new .() ~ delete _;

	public bool mFastBoot;
	public bool mPal;
	public bool mNtscJ;
	public uint32 Frequency => 33868800;
	public uint32 GpuFrequency => mPal ? 53222400U : 53693175U;

	uint32 mRandState = 0x1badb002;

	public this()
	{
		mSched.InitHost();
		mBus = new Bus(this);
		mMemory = new MemoryControl(this);
		mCpu = new Cpu(this);
		mGpu = new Gpu(this);
		mSpu = new Spu(this);
		mMdec = new Mdec(this);
		mDisc = new Disc(this);
		mInterrupt = new Interrupt(this);
		mPeripheral = new Peripheral(this);
		mDma = new Dma(this);
		mTimer = new Timer(this);
		mCpu.Load();
		mPeripheral.mController[0] = new DigitalGamepad();
		mPeripheral.mMemoryCard[0] = new MemoryCard(this);
		mBios.Allocate(512 * 1024);
		mBios.mWritable = false;
	}

	public ~this()
	{
		delete mTimer;
		delete mDma;
		delete mPeripheral;
		delete mInterrupt;
		delete mDisc;
		delete mMdec;
		delete mSpu;
		delete mGpu;
		delete mCpu;
		delete mMemory;
		delete mBus;
	}

	public uint32 Rnd()
	{
		mRandState ^= mRandState << 13;
		mRandState ^= mRandState >> 17;
		mRandState ^= mRandState << 5;
		return mRandState;
	}

	public bool LoadBios(Span<uint8> data, String error)
	{
		if (data.Length != 512 * 1024)
		{
			error.AppendF("BIOS must be 512 KiB (got {} bytes)", data.Length);
			return false;
		}
		for (uint32 i = 0; i < 512 * 1024; i += 4)
			*(uint32*)(&mBios.mData[i]) = *(uint32*)(&data[(int)i]);
		return true;
	}

	public void Power(bool reset)
	{
		mSched.Reset();
		mMemory.Power(reset);
		mCpu.Power(reset);
		mGpu.Power(reset);
		mSpu.Power(reset);
		mMdec.Power(reset);
		mDisc.Power(reset);
		mInterrupt.Power(reset);
		mPeripheral.Power(reset);
		mDma.Power(reset);
		mTimer.Power(reset);
		mSched.Power(mCpu.mThread);
	}

	public void RunFrame()
	{
		mSched.Enter();
	}
}

class Interrupt : MemDevice
{
	public enum Src : uint32 { Vblank, GPU, CDROM, DMA, Timer0, Timer1, Timer2, Peripheral, SIO, SPU, PIO }

	public struct Source
	{
		public bool line, stat, mask;
		public bool Poll() => stat && mask;
		public bool Level() => stat;
		public void Raise() mut { line = true; stat = true; }
		public void Lower() mut { line = false; }
		public void Acknowledge() mut { stat = false; }
	}

	Ps1 mSys;
	public Source[11] mSrc;

	public this(Ps1 sys) { mSys = sys; }

	public void Poll()
	{
		let cpu = mSys.mCpu;
		bool interruptsWerePending = cpu.InterruptsPendingMask() != 0;
		bool lineLevel = false;
		for (int i < 11) lineLevel = lineLevel || mSrc[i].Poll();
		cpu.mCauseInterruptPending = (cpu.mCauseInterruptPending & ~4U) | (lineLevel ? 4U : 0);
		if (!interruptsWerePending && cpu.InterruptsPendingMask() != 0) cpu.mDelayInterrupt = 2;
	}

	public bool Level(uint32 source) => source < 11 ? mSrc[(int)source].Level() : false;

	public void Raise(uint32 source)
	{
		if (source >= 11) return;
		if (!mSrc[(int)source].line)
		{
			mSrc[(int)source].Raise();
			Poll();
		}
	}

	public void Lower(uint32 source)
	{
		if (source >= 11) return;
		if (mSrc[(int)source].line)
		{
			mSrc[(int)source].Lower();
			Poll();
		}
	}

	public void Pulse(uint32 source)
	{
		Raise(source);
		Lower(source);
	}

	public void Drive(uint32 source, bool lineValue)
	{
		if (!lineValue) Lower(source);
		else Raise(source);
	}

	public void Power(bool reset)
	{
		for (int i < 11) mSrc[i] = default;
	}

	public override uint32 ReadByte(uint32 address) => 0;
	public override uint32 ReadHalf(uint32 address) => 0;

	public override uint32 ReadWord(uint32 address)
	{
		uint32 data = 0;
		if (address == 0x1f801070) // I_STAT
		{
			for (int i < 11) data |= mSrc[i].stat ? 1U << i : 0;
			return data;
		}
		if (address == 0x1f801074) // I_MASK
		{
			for (int i < 11) data |= mSrc[i].mask ? 1U << i : 0;
			return data;
		}
		return data;
	}

	public override void WriteByte(uint32 address, uint32 data) {}
	public override void WriteHalf(uint32 address, uint32 data) {}

	public override void WriteWord(uint32 address, uint32 data)
	{
		if (address == 0x1f801070) // I_STAT
		{
			for (int i < 11) if (((data >> i) & 1) == 0) mSrc[i].Acknowledge();
			Poll();
			return;
		}
		if (address == 0x1f801074) // I_MASK
		{
			for (int i < 11) mSrc[i].mask = ((data >> i) & 1) != 0;
			Poll();
			return;
		}
	}
}

class TimerSource
{
	Ps1 mSys;
	Timer mSelf;
	public uint32 id;

	public uint32 counter, target; // n16
	public bool synchronize, syncFreeRun;
	public uint32 mode;
	public bool resetMode, irqOnTarget, irqOnSaturate, irqRepeat, irqMode, clock, divider;
	public bool irqLine = true; // 0 = active
	public bool reachedTarget, reachedSaturate;
	public uint32 unknown;
	public bool paused, irqTriggered, resetPending;
	public uint32 wait;

	public this(Ps1 sys, Timer self, uint32 id) { mSys = sys; mSelf = self; this.id = id; }

	public bool SyncActive => synchronize && !syncFreeRun;

	public void Step(uint32 clocksIn = 1)
	{
		var clocks = clocksIn;
		if (SyncActive && paused) return;

		if (!resetMode && !resetPending && wait == 0 && !irqOnTarget && !irqOnSaturate)
		{
			uint32 toTarget = (target - counter) & 0xffff;
			uint32 toSaturate = (0xffff - counter) & 0xffff;
			if (toTarget == 0) toTarget = 0x10000;
			if (toSaturate == 0) toSaturate = 0x10000;
			if (clocks >= toTarget) reachedTarget = true;
			if (clocks >= toSaturate) reachedSaturate = true;
			counter = (counter + clocks) & 0xffff;
			return;
		}

		while (clocks > 0)
		{
			if (resetPending)
			{
				counter = 0;
				resetPending = false;
				wait = 1;
				clocks--;
				continue;
			}

			if (wait != 0)
			{
				if (clocks <= wait)
				{
					wait -= clocks;
					break;
				}

				clocks -= wait;
				wait = 0;
				continue;
			}

			uint32 counter16 = counter & 0xffff;

			uint32 toTarget = (target - counter16) & 0xffff;
			uint32 toSaturate = (0xffff - counter16) & 0xffff;
			if (toTarget == 0) toTarget = 0x10000;
			if (toSaturate == 0) toSaturate = 0x10000;

			uint32 stepClocks = Math.Min(clocks, Math.Min(toTarget, toSaturate));
			if (stepClocks < 1) stepClocks = 1;

			counter = (counter + stepClocks) & 0xffff;
			clocks -= stepClocks;

			uint32 current = counter & 0xffff;
			bool hitTarget = current == target;
			bool hitSaturate = current == 0xffff;

			if (hitTarget)
			{
				reachedTarget = true;
				if (irqOnTarget) Irq();
			}

			if (hitSaturate)
			{
				reachedSaturate = true;
				if (irqOnSaturate) Irq();
			}

			if (hitTarget && resetMode)
			{
				resetPending = true;
			}
		}
	}

	public uint32 NextEvent()
	{
		if (SyncActive && paused) return 0;

		bool targetIrq = irqOnTarget && (irqRepeat || !irqTriggered);
		bool saturateIrq = irqOnSaturate && (irqRepeat || !irqTriggered);
		if (!targetIrq && !saturateIrq) return 0;

		if (resetPending) return 1;

		uint32 counter16 = counter & 0xffff;
		uint32 toTarget = (target - counter16) & 0xffff;
		uint32 toSaturate = (0xffff - counter16) & 0xffff;
		if (toTarget == 0) toTarget = 0x10000;
		if (toSaturate == 0) toSaturate = 0x10000;

		uint32 next = 0x10000;
		if (targetIrq) next = Math.Min(next, toTarget);
		if (saturateIrq) next = Math.Min(next, toSaturate);

		return wait + next;
	}

	void Irq()
	{
		if (!irqTriggered)
		{
			let intr = mSys.mInterrupt;
			if (!irqMode)
			{
				intr.Pulse((uint32)Interrupt.Src.Timer0 + id);
			}
			else
			{
				irqLine = !irqLine;
				if (!irqLine) intr.Raise((uint32)Interrupt.Src.Timer0 + id);
				if (irqLine) intr.Lower((uint32)Interrupt.Src.Timer0 + id);
			}
			if (!irqRepeat) irqTriggered = true;
		}
	}

	public void Reset()
	{
		counter = 0;
		resetPending = false;
		wait = 0;

		let gpu = mSys.mGpu;
		switch (id)
		{
		case 0:
			if (!SyncActive) paused = false;
			else if (mode == 0) paused = gpu.Hblank();
			else if (mode == 1) paused = false;
			else if (mode == 2) paused = !gpu.Hblank();
			else if (mode == 3) paused = true;
		case 1:
			if (!SyncActive) paused = false;
			else if (mode == 0) paused = gpu.Vblank();
			else if (mode == 1) paused = false;
			else if (mode == 2) paused = !gpu.Vblank();
			else if (mode == 3) paused = true;
		default: paused = mode == 3 || mode == 0;
		}
	}
}

class Timer : MemDevice
{
	const uint32 WaitCycles = 1;
	Ps1 mSys;
	public uint32 mDivclock;
	public TimerSource[3] mTimers;

	public this(Ps1 sys)
	{
		mSys = sys;
		for (uint32 i < 3) mTimers[i] = new TimerSource(sys, this, i);
	}

	public ~this() { for (int i < 3) delete mTimers[i]; }

	public void Step(uint32 clocks)
	{
		uint32[3] timerClocks = .(clocks, clocks, clocks);

		for (int id < 3)
		{
			if (mTimers[id].wait == 0) continue;

			if (timerClocks[id] <= mTimers[id].wait)
			{
				mTimers[id].wait -= timerClocks[id];
				timerClocks[id] = 0;
			}
			else
			{
				timerClocks[id] -= mTimers[id].wait;
				mTimers[id].wait = 0;
			}
		}

		mDivclock += timerClocks[2];

		{
			if (!mTimers[0].clock) mTimers[0].Step(timerClocks[0]);
			if (!mTimers[1].clock) mTimers[1].Step(timerClocks[1]);
			if (!mTimers[2].divider)
			{
				if (!mTimers[2].synchronize || mTimers[2].mode == 1 || mTimers[2].mode == 2)
					mTimers[2].Step(timerClocks[2]);
			}
		}

		uint32 dividedClocks = mDivclock / 8;
		mDivclock %= 8;
		if (dividedClocks != 0 && mTimers[2].divider)
		{
			if (!mTimers[2].synchronize || mTimers[2].mode == 1 || mTimers[2].mode == 2)
				mTimers[2].Step(dividedClocks);
		}

		UpdateNextEvent();
	}

	public void Hsync(bool line)
	{
		if (mTimers[0].SyncActive)
		{
			switch (mTimers[0].mode)
			{
			case 0: mTimers[0].paused = line;
			case 1: if (line) mTimers[0].counter = 0;
			case 2: if (line) mTimers[0].counter = 0; mTimers[0].paused = !line;
			case 3: if (line) { mTimers[0].paused = false; mTimers[0].syncFreeRun = true; }
			}
		}

		if (mTimers[1].clock && line)
		{
			mTimers[1].Step();
		}

		UpdateNextEvent();
	}

	public void Vsync(bool line)
	{
		if (mTimers[1].SyncActive)
		{
			switch (mTimers[1].mode)
			{
			case 0: mTimers[1].paused = line;
			case 1: if (line) mTimers[1].counter = 0;
			case 2: if (line) mTimers[1].counter = 0; mTimers[1].paused = !line;
			case 3: if (line) { mTimers[1].paused = false; mTimers[1].syncFreeRun = true; }
			}
		}

		UpdateNextEvent();
	}

	public void UpdateNextEvent()
	{
		let cpu = mSys.mCpu;
		uint32 clocks;
		if (!mTimers[0].clock)
		{
			if ((clocks = mTimers[0].NextEvent()) != 0) cpu.SetNextEvent(clocks);
		}

		if (!mTimers[1].clock)
		{
			if ((clocks = mTimers[1].NextEvent()) != 0) cpu.SetNextEvent(clocks);
		}

		if (!mTimers[2].synchronize || mTimers[2].mode == 1 || mTimers[2].mode == 2)
		{
			if (!mTimers[2].divider)
			{
				if ((clocks = mTimers[2].NextEvent()) != 0) cpu.SetNextEvent(clocks);
			}
			else
			{
				uint32 ticks;
				if ((ticks = mTimers[2].NextEvent()) != 0)
				{
					clocks = 8 - mDivclock + (ticks - 1) * 8;
					cpu.SetNextEvent(clocks);
				}
			}
		}
	}

	public void Power(bool reset)
	{
		mDivclock = 0;
		for (int i < 3)
		{
			let t = mTimers[i];
			t.counter = 0; t.target = 0; t.synchronize = false; t.syncFreeRun = false; t.mode = 0;
			t.resetMode = false; t.irqOnTarget = false; t.irqOnSaturate = false; t.irqRepeat = false; t.irqMode = false;
			t.clock = false; t.divider = false; t.irqLine = true; t.reachedTarget = false; t.reachedSaturate = false;
			t.unknown = 0; t.paused = false; t.irqTriggered = false; t.resetPending = false; t.wait = 0;
		}

		UpdateNextEvent();
	}

	public override uint32 ReadByte(uint32 address) => 0;
	public override uint32 ReadHalf(uint32 address) => 0;

	public override uint32 ReadWord(uint32 address)
	{
		uint32 data = 0;
		uint32 c = (address >> 4) & 3;
		uint32 addr = address & 0x1fffffcf;

		if (addr == 0x1f801100 && c <= 2) return mTimers[c].counter & 0xffff;
		if (addr == 0x1f801100 && c == 3) return 0x0030;

		if (addr == 0x1f801104 && c <= 2)
		{
			let t = mTimers[c];
			data |= t.synchronize ? 1U : 0;
			data |= (t.mode & 3) << 1;
			data |= t.resetMode ? 1U << 3 : 0;
			data |= t.irqOnTarget ? 1U << 4 : 0;
			data |= t.irqOnSaturate ? 1U << 5 : 0;
			data |= t.irqRepeat ? 1U << 6 : 0;
			data |= t.irqMode ? 1U << 7 : 0;
			data |= t.clock ? 1U << 8 : 0;
			data |= t.divider ? 1U << 9 : 0;
			data |= t.irqLine ? 1U << 10 : 0;
			data |= t.reachedTarget ? 1U << 11 : 0;
			data |= t.reachedSaturate ? 1U << 12 : 0;
			t.reachedTarget = false;
			t.reachedSaturate = false;
			return data;
		}

		if (addr == 0x1f801104 && c == 3) return data;

		if (addr == 0x1f801108 && c <= 2) return mTimers[c].target & 0xffff;
		if (addr == 0x1f801108 && c == 3) return data;
		return data;
	}

	public override void WriteByte(uint32 address, uint32 data) {}
	public override void WriteHalf(uint32 address, uint32 data) {}

	public override void WriteWord(uint32 address, uint32 data)
	{
		uint32 c = (address >> 4) & 3;
		uint32 addr = address & 0x1fffffcf;

		if (addr == 0x1f801100 && c <= 2)
		{
			mTimers[c].counter = data & 0xffff;
			mTimers[c].resetPending = false;
			mTimers[c].wait = WaitCycles;
			UpdateNextEvent();
			return;
		}

		if (addr == 0x1f801100 && c == 3) return;

		if (addr == 0x1f801104 && c <= 2)
		{
			let t = mTimers[c];
			t.synchronize = (data & 1) != 0;
			t.syncFreeRun = false;
			t.mode = (data >> 1) & 3;
			t.resetMode = ((data >> 3) & 1) != 0;
			t.irqOnTarget = ((data >> 4) & 1) != 0;
			t.irqOnSaturate = ((data >> 5) & 1) != 0;
			t.irqRepeat = ((data >> 6) & 1) != 0;
			t.irqMode = ((data >> 7) & 1) != 0;
			t.clock = ((data >> 8) & 1) != 0;
			t.divider = ((data >> 9) & 1) != 0;
			t.irqLine = true;
			mSys.mInterrupt.Lower((uint32)Interrupt.Src.Timer0 + c);

			let gpu = mSys.mGpu;
			if (c == 0)
			{
				if (t.synchronize && t.mode == 0) t.paused = gpu.Hblank();
				if (t.synchronize && t.mode == 1) t.paused = false;
				if (t.synchronize && t.mode == 2) t.paused = !gpu.Hblank();
				if (t.synchronize && t.mode == 3) t.paused = true;
				if (!t.synchronize) t.paused = false;
			}

			if (c == 1)
			{
				if (t.synchronize && t.mode == 0) t.paused = gpu.Vblank();
				if (t.synchronize && t.mode == 1) t.paused = false;
				if (t.synchronize && t.mode == 2) t.paused = !gpu.Vblank();
				if (t.synchronize && t.mode == 3) t.paused = true;
				if (!t.synchronize) t.paused = false;
			}

			if (c == 2) t.paused = t.mode == 3 || t.mode == 0;

			t.counter = 0;
			t.irqTriggered = false;
			t.resetPending = false;
			t.wait = WaitCycles;
			UpdateNextEvent();
			return;
		}

		if (addr == 0x1f801104 && c == 3) return;

		if (addr == 0x1f801108 && c <= 2)
		{
			mTimers[c].target = data & 0xffff;
			UpdateNextEvent();
			return;
		}
	}
}

class DmaChannel
{
	public enum State : uint8 { Idle, Running }

	Ps1 mSys;
	public uint32 id;

	public bool masterEnable;
	public uint32 priority; // n3
	public uint32 address;  // n24
	public uint32 length;   // n16
	public uint32 blocks;   // n16
	public bool direction, decrement;
	public uint32 synchronization; // n2
	public bool choppingEnable;
	public uint32 choppingDmaWindow, choppingCpuWindow; // n3
	public bool enable, trigger;
	public uint32 unknown; // n2
	public bool irqEnable, irqFlag;
	public uint32 chainAddress; // n24
	public uint32 chainLength;  // n8
	public State state;

	public this(Ps1 sys, uint32 id) { mSys = sys; this.id = id; }

	public bool DmaRequest()
	{
		if (trigger) return true;
		if (!direction)
		{
			switch (id)
			{
			case 1: return mSys.mMdec.CanReadDMA();
			case 2: return mSys.mGpu.CanReadDMA();
			case 3: return mSys.mDisc.CanReadDMA();
			case 4: return mSys.mSpu.CanReadDMA();
			default: break;
			}
		}
		else
		{
			switch (id)
			{
			case 0: return mSys.mMdec.CanWriteDMA();
			case 2: return mSys.mGpu.CanWriteDMA();
			case 4: return mSys.mSpu.CanWriteDMA();
			default: break;
			}
		}
		return false;
	}

	public bool Kick()
	{
		let dma = mSys.mDma;
		if (mSys.mCpu.BusAccess) return false;
		if (!masterEnable) return false;
		if (!enable) return false;

		if (state == .Idle)
		{
			if (!DmaRequest()) return false;

			if (synchronization != 0) trigger = false;
			state = .Running;
			dma.mRunningMask |= (uint8)(1 << (int)id);
			return true;
		}

		return false;
	}

	public bool Step()
	{
		let dma = mSys.mDma;
		if (!masterEnable || !enable)
		{
			if (state == .Running)
			{
				state = .Idle;
				dma.mRunningMask &= (uint8)~(1 << (int)id);
			}
			return false;
		}
		if (state == .Idle && mSys.mCpu.BusAccess)
		{
			dma.mBlocked = true;
			return false;
		}

		if (state == .Idle)
		{
			if (!DmaRequest())
			{
				dma.mBlocked = true;
				return false;
			}

			if (synchronization != 0) trigger = false;
			state = .Running;
			dma.mRunningMask |= (uint8)(1 << (int)id);
		}

		switch (synchronization)
		{
		case 0: TransferBlock();
		case 1: TransferBlock();
		case 2: TransferChain();
		default: break;
		}

		if (!enable)
		{
			if (irqEnable)
			{
				irqFlag = true;
				dma.IrqPoll();
			}
		}

		state = .Idle;
		dma.mRunningMask &= (uint8)~(1 << (int)id);
		if (synchronization == 0 && choppingEnable)
		{
			dma.mCounter = 1 << (int)choppingCpuWindow;
			dma.StepClocks((uint32)dma.mCounter);
		}

		return true;
	}

	uint32 ReadWordMem(uint32 addr)
	{
		if ((addr & 0x1fffffff) <= 0x007fffff) return mSys.mCpu.mRam.ReadWord(addr);
		return mSys.mBus.Read(Sz.Word, addr);
	}

	void WriteWordMem(uint32 addr, uint32 data)
	{
		if ((addr & 0x1fffffff) <= 0x007fffff) { mSys.mCpu.mRam.WriteWord(addr, data); return; }
		mSys.mBus.Write(Sz.Word, addr, data);
	}

	void TransferBlock()
	{
		let dma = mSys.mDma;
		uint32 addr = this.address & ~3U;
		uint32 startingAddress = addr;
		uint32 len = this.length & 0xffff;
		uint32 timeout = (synchronization == 0 && choppingEnable) ? (1U << (int)choppingDmaWindow) : 0xffffffffU;
		int32 stepV = decrement ? -4 : 4;
		uint32 clocks = 0;
		uint32 wordsTransferred = 0;

		let bus = mSys.mBus;

		if (!direction)
		{
			switch (id)
			{
			case 1:
				repeat
				{
					uint32 destination = mSys.mMdec.DmaAddress(addr);
					WriteWordMem(destination, mSys.mMdec.ReadDMA());
					addr += (uint32)stepV;
					wordsTransferred++;
				}
				while ((len = (len - 1) & 0xffff) != 0 && --timeout != 0);
			case 2:
				repeat
				{
					WriteWordMem(addr, mSys.mGpu.ReadDMA());
					addr += (uint32)stepV;
					wordsTransferred++;
				}
				while ((len = (len - 1) & 0xffff) != 0 && --timeout != 0);
			case 3:
				repeat
				{
					WriteWordMem(addr, mSys.mDisc.ReadDMA());
					addr += (uint32)stepV;
					wordsTransferred++;
				}
				while ((len = (len - 1) & 0xffff) != 0 && --timeout != 0);
			case 4:
				repeat
				{
					WriteWordMem(addr, mSys.mSpu.ReadDMA());
					addr += (uint32)stepV;
					wordsTransferred++;
				}
				while ((len = (len - 1) & 0xffff) != 0 && --timeout != 0);
			case 6:
				repeat
				{
					uint32 data = (addr - 4) & 0xfffffc;
					if (len == 1) data = 0xffffff;
					WriteWordMem(addr, data);
					addr += (uint32)stepV;
					wordsTransferred++;
				}
				while ((len = (len - 1) & 0xffff) != 0 && --timeout != 0);
			default: break;
			}
		}
		else
		{
			switch (id)
			{
			case 0:
				repeat
				{
					mSys.mMdec.WriteDMA(ReadWordMem(addr));
					addr += (uint32)stepV;
					wordsTransferred++;
				}
				while ((len = (len - 1) & 0xffff) != 0 && --timeout != 0);
			case 2:
				repeat
				{
					mSys.mGpu.WriteDMA(ReadWordMem(addr));
					addr += (uint32)stepV;
					wordsTransferred++;
				}
				while ((len = (len - 1) & 0xffff) != 0 && --timeout != 0);
			case 4:
				repeat
				{
					mSys.mSpu.WriteDMA(ReadWordMem(addr));
					addr += (uint32)stepV;
					wordsTransferred++;
				}
				while ((len = (len - 1) & 0xffff) != 0 && --timeout != 0);
			default: break;
			}
		}

		uint32 bytes = wordsTransferred * 4;

		if (!direction) // DMA -> CPU
		{
			switch (id)
			{
			case 1: // MDECout
				clocks += bus.CalcAccessTime(true, true, startingAddress, bytes);
				clocks += bus.CalcAccessTime(false, true, 0x1f801820, bytes);
			case 2: // GPU
				clocks += bus.CalcAccessTime(true, true, startingAddress, bytes);
				clocks += bus.CalcAccessTime(false, true, 0x1f801810, bytes);
			case 3: // CDROM
				clocks += bus.CalcAccessTime(true, true, startingAddress, bytes);
				clocks += bus.CalcAccessTime(false, true, 0x1f801802, bytes);
			case 4: // SPU
				clocks += bus.CalcAccessTime(true, true, startingAddress, bytes);
				clocks += bus.CalcAccessTime(false, true, 0x1f801c00, bytes);
			case 6: // OTC
				clocks += bus.CalcAccessTime(true, true, startingAddress, bytes);
			default: break;
			}
		}
		else // CPU -> DMA
		{
			switch (id)
			{
			case 0: // MDECin
				clocks += bus.CalcAccessTime(false, true, startingAddress, bytes);
				clocks += bus.CalcAccessTime(true, true, 0x1f801820, bytes);
			case 2: // GPU
				clocks += Math.Max(bus.CalcAccessTime(false, true, startingAddress, bytes), bus.CalcAccessTime(true, true, 0x1f801810, bytes));
				clocks += bus.CalcAccessTime(true, true, 0x1f801810, 4);
			case 4: // SPU
				clocks += bus.CalcAccessTime(false, true, startingAddress, bytes);
				clocks += bus.CalcAccessTime(true, true, 0x1f801c00, bytes);
			default: break;
			}
		}

		dma.mCounter = (int32)clocks;
		dma.StepClocks(clocks);

		if (synchronization == 0)
		{
			if (choppingEnable)
			{
				this.length = len;
				this.address = addr & 0xffffff;
			}

			if (len == 0)
			{
				enable = false;
				trigger = false;
				dma.mEnabledMask &= (uint8)~(1 << (int)id);
			}
			return;
		}

		this.address = addr & 0xffffff;
		if (len == 0)
		{
			this.blocks = (this.blocks - 1) & 0xffff;
			if (blocks == 0)
			{
				enable = false;
				trigger = false;
				dma.mEnabledMask &= (uint8)~(1 << (int)id);
			}
		}
	}

	void TransferChain()
	{
		let dma = mSys.mDma;
		let bus = mSys.mBus;
		uint32 addr = this.address & ~3U;
		uint32 startingAddress = addr;
		uint32 clocks = 0;

		uint32 clocksPerWord = 0;
		switch (id)
		{
		case 0: clocksPerWord = bus.CalcAccessTime(false, true, startingAddress, 4) + bus.CalcAccessTime(true, true, 0x1f801820, 4);
		case 2: clocksPerWord = bus.CalcAccessTime(false, true, startingAddress, 4) + bus.CalcAccessTime(true, true, 0x1f801810, 4);
		case 4: clocksPerWord = bus.CalcAccessTime(false, true, startingAddress, 4) + bus.CalcAccessTime(true, true, 0x1f801c00, 4);
		default: break;
		}

		repeat
		{
			uint32 data = mSys.mCpu.mRam.ReadWord(addr & 0xfffffc);
			addr += 4;

			if (chainLength == 0)
			{
				chainAddress = data & 0xffffff;
				chainLength = data >> 24;
			}
			else if (chainLength-- != 0)
			{
				if (id == 2)
				{
					mSys.mGpu.WriteDMA(data);
				}
				else
				{
					switch (id)
					{
					case 0: mSys.mMdec.WriteDMA(data);
					case 4: mSys.mSpu.WriteDMA(data);
					default: break;
					}
				}
			}

			clocks += clocksPerWord;

			if (chainLength == 0) { addr = chainAddress; break; }
		}
		while (true);

		dma.mCounter = (int32)clocks;
		dma.StepClocks(clocks);

		this.address = addr & 0xffffff;
		if ((addr & 0x800000) != 0)
		{
			enable = false;
			trigger = false;
			dma.mEnabledMask &= (uint8)~(1 << (int)id);
		}
	}
}

class Dma : MemDevice, IThreadMain
{
	Ps1 mSys;
	public Thread mThread;

	public bool mIrqForce, mIrqEnable, mIrqFlag;
	public uint32 mIrqUnknown;
	public DmaChannel[7] mChannels;
	public uint32 mControlUnknown;
	public uint8 mRunningMask, mEnabledMask;
	public uint32[7] mChannelsByPriority;
	public int32 mCounter;
	const uint32 BusReleaseCycles = 8;
	public bool mBlocked;

	public this(Ps1 sys)
	{
		mSys = sys;
		mThread = new Thread(sys.mSched, this);
		for (uint32 i < 7) mChannels[i] = new DmaChannel(sys, i);
	}

	public ~this()
	{
		delete mThread;
		for (int i < 7) delete mChannels[i];
	}

	public bool Active => mRunningMask != 0;

	static uint32 ChIdx(uint32 address) { uint32 i = (address >> 4) & 7; return i < 7 ? i : 6; }

	public uint32 CpuReleaseWindow()
	{
		uint32 clocks = BusReleaseCycles;
		for (int i < 7)
		{
			let channel = mChannels[i];
			if (channel.state != .Running) continue;
			if (channel.synchronization == 0 && channel.choppingEnable)
				clocks = Math.Min(clocks, 1U << (int)channel.choppingCpuWindow);
		}
		return clocks;
	}

	public void Main()
	{
		uint8 active = mEnabledMask | mRunningMask;
		if (active == 0)
		{
			StepClocks(mCounter > 0 ? (uint32)mCounter : 128U);
			return;
		}

		mBlocked = false;
		for (int i < 7)
		{
			uint32 id = mChannelsByPriority[i];
			if ((active & (1 << (int)id)) == 0) continue;
			if (mChannels[id].Step())
			{
				if (mChannels[id].synchronization == 0 && mChannels[id].choppingEnable) return;
				StepClocks(BusReleaseCycles);
				return;
			}
		}

		StepClocks(mBlocked ? 1U : mCounter > 0 ? (uint32)mCounter : 128U);
	}

	public bool CanSkipWait()
	{
		if (!mBlocked || mRunningMask != 0) return false;
		if (mSys.mCpu.BusAccess) return true;
		if (mEnabledMask == (1 << 2)) return !mChannels[2].trigger && !mSys.mGpu.CanWriteDMA();
		if (mEnabledMask == 0) return false;
		for (int id < 7)
		{
			if ((mEnabledMask & (1 << id)) != 0 && mChannels[id].DmaRequest()) return false;
		}
		return true;
	}

	public void SkipBusWait(uint64 time, bool allowed)
	{
		if (!allowed || mThread.mClock >= time) return;
		uint64 delta = time - mThread.mClock;
		uint64 rem = delta % mThread.mScalar;
		uint32 clocks = (uint32)(delta / mThread.mScalar + (rem != 0 ? 1UL : 0UL));
		mCounter -= (int32)clocks;
		mThread.Step(clocks);
	}

	public void StepClocks(uint32 clocks)
	{
		mCounter -= (int32)clocks;
		mThread.Step(clocks);
		mThread.Synchronize();
	}

	public void Power(bool reset)
	{
		mThread.Create(mSys.Frequency);

		mIrqForce = false; mIrqEnable = false; mIrqFlag = false; mIrqUnknown = 0;
		mControlUnknown = 0;
		for (uint32 n < 7)
		{
			let c = mChannels[n];
			c.masterEnable = false; c.priority = 1 + n; c.address = 0; c.length = 0; c.blocks = 0;
			c.direction = false; c.decrement = false; c.synchronization = 0;
			c.choppingEnable = false; c.choppingDmaWindow = 0; c.choppingCpuWindow = 0;
			c.enable = false; c.trigger = false; c.unknown = 0;
			c.irqEnable = false; c.irqFlag = false; c.chainAddress = 0; c.chainLength = 0; c.state = .Idle;
		}
		for (int i < 7) mChannelsByPriority[i] = 0;
		mCounter = 0;
		mBlocked = false;
		mRunningMask = 0;
		mEnabledMask = 0;
		SortChannelsByPriority();
	}

	void SortChannelsByPriority()
	{
		bool[7] selected = default;
		for (int index < 7)
		{
			uint32 id = 8, lowest = 8;
			for (int search < 7)
			{
				if (selected[search]) continue;
				if (mChannels[search].priority <= lowest)
				{
					lowest = mChannels[search].priority;
					id = (uint32)search;
				}
			}
			selected[id] = true;
			mChannelsByPriority[index] = id;
		}
	}

	public void IrqPoll()
	{
		bool previous = mIrqFlag;
		mIrqFlag = mIrqForce;
		if (mIrqEnable)
		{
			for (int i < 7) mIrqFlag = mIrqFlag || mChannels[i].irqFlag;
		}
		if (!previous && mIrqFlag) mSys.mInterrupt.Raise((uint32)Interrupt.Src.DMA);
		if (!mIrqFlag) mSys.mInterrupt.Lower((uint32)Interrupt.Src.DMA);
	}

	public override uint32 ReadByte(uint32 address)
	{
		let channel = mChannels[ChIdx(address)];
		if ((address & 0x1fffff8f) == 0x1f801084) return channel.length & 0xff;
		if ((address & 0x1fffff8f) == 0x1f801085) return (channel.length >> 8) & 0xff;
		if ((address & 0x1fffff8f) == 0x1f801086) return channel.blocks & 0xff;
		if ((address & 0x1fffff8f) == 0x1f801087) return (channel.blocks >> 8) & 0xff;
		return 0;
	}

	public override uint32 ReadHalf(uint32 address)
	{
		let channel = mChannels[ChIdx(address)];
		if ((address & 0x1fffff8e) == 0x1f801084) return channel.length;
		if ((address & 0x1fffff8e) == 0x1f801086) return channel.blocks;
		return 0;
	}

	public override uint32 ReadWord(uint32 address)
	{
		uint32 data = 0;

		// DPCR: DMA Control
		if (address == 0x1f8010f0)
		{
			for (int i < 7)
			{
				data |= (mChannels[i].priority & 7) << (i * 4);
				data |= mChannels[i].masterEnable ? 1U << (i * 4 + 3) : 0;
			}
			data |= (mControlUnknown & 15) << 28;
			return data;
		}

		// DICR: DMA Interrupt
		if (address == 0x1f8010f4)
		{
			data |= mIrqUnknown & 63;
			data |= mIrqForce ? 1U << 15 : 0;
			for (int i < 7)
			{
				data |= mChannels[i].irqEnable ? 1U << (16 + i) : 0;
				data |= mChannels[i].irqFlag ? 1U << (24 + i) : 0;
			}
			data |= mIrqEnable ? 1U << 23 : 0;
			data |= mIrqFlag ? 1U << 31 : 0;
			return data;
		}

		if (address == 0x1f8010f8) return 0x7fe358d1;
		if (address == 0x1f8010fc) return 0x00fffff7;

		let channel = mChannels[ChIdx(address)];

		// DnMADR: DMA Base Address
		if ((address & 0x1fffff8f) == 0x1f801080) return channel.address & 0xffffff;

		// DnBCR: DMA Block Control
		if ((address & 0x1fffff8f) == 0x1f801084) return (channel.length & 0xffff) | ((channel.blocks & 0xffff) << 16);

		// DnCHCR: DMA Channel Control
		if ((address & 0x1fffff8f) == 0x1f801088 || (address & 0x1fffff8f) == 0x1f80108c)
		{
			data |= channel.direction ? 1U : 0;
			data |= channel.decrement ? 2U : 0;
			data |= channel.choppingEnable ? 1U << 8 : 0;
			data |= (channel.synchronization & 3) << 9;
			data |= (channel.choppingDmaWindow & 7) << 16;
			data |= (channel.choppingCpuWindow & 7) << 20;
			data |= channel.enable ? 1U << 24 : 0;
			data |= channel.trigger ? 1U << 28 : 0;
			data |= (channel.unknown & 3) << 29;
			return data;
		}

		return data;
	}

	public override void WriteByte(uint32 address, uint32 data)
	{
		let channel = mChannels[ChIdx(address)];
		if ((address & 0x1fffff8f) == 0x1f801084) { channel.length = (channel.length & 0xff00) | (data & 0xff); return; }
		if ((address & 0x1fffff8f) == 0x1f801085) { channel.length = (channel.length & 0x00ff) | ((data & 0xff) << 8); return; }
		if ((address & 0x1fffff8f) == 0x1f801086) { channel.blocks = (channel.blocks & 0xff00) | (data & 0xff); return; }
		if ((address & 0x1fffff8f) == 0x1f801087) { channel.blocks = (channel.blocks & 0x00ff) | ((data & 0xff) << 8); return; }
	}

	public override void WriteHalf(uint32 address, uint32 data)
	{
		let channel = mChannels[ChIdx(address)];
		if ((address & 0x1fffff8e) == 0x1f801084) { channel.length = data & 0xffff; return; }
		if ((address & 0x1fffff8e) == 0x1f801086) { channel.blocks = data & 0xffff; return; }
	}

	public override void WriteWord(uint32 address, uint32 data)
	{
		// DPCR: DMA Control
		if (address == 0x1f8010f0)
		{
			for (int i < 7)
			{
				mChannels[i].priority = (data >> (i * 4)) & 7;
				mChannels[i].masterEnable = ((data >> (i * 4 + 3)) & 1) != 0;
			}
			mControlUnknown = (data >> 28) & 15;
			SortChannelsByPriority();
			mEnabledMask = 0;
			for (int id < 7)
			{
				if (mChannels[id].masterEnable && mChannels[id].enable) mEnabledMask |= (uint8)(1 << id);
				if (!mChannels[id].masterEnable) mRunningMask &= (uint8)~(1 << id);
			}
			return;
		}

		// DICR: DMA Interrupt
		if (address == 0x1f8010f4)
		{
			mIrqUnknown = data & 63;
			mIrqForce = ((data >> 15) & 1) != 0;
			for (int i < 7) mChannels[i].irqEnable = ((data >> (16 + i)) & 1) != 0;
			mIrqEnable = ((data >> 23) & 1) != 0;
			for (int i < 7) if (((data >> (24 + i)) & 1) != 0) mChannels[i].irqFlag = false;
			IrqPoll();
			return;
		}

		if (address == 0x1f8010f8 || address == 0x1f8010fc) return;

		uint32 ci = (address >> 4) & 7;
		if (ci >= 7) return;
		let channel = mChannels[ci];

		// DnMADR: DMA Base Address
		if ((address & 0x1fffff8f) == 0x1f801080)
		{
			channel.address = data & 0xffffff;
			return;
		}

		// DnBCR: DMA Block Control
		if ((address & 0x1fffff8f) == 0x1f801084)
		{
			channel.length = data & 0xffff;
			channel.blocks = (data >> 16) & 0xffff;
			return;
		}

		// DnCHCR: DMA Channel Control
		if ((address & 0x1fffff8f) == 0x1f801088 || (address & 0x1fffff8f) == 0x1f80108c)
		{
			channel.direction = (data & 1) != 0;
			channel.decrement = (data & 2) != 0;
			channel.choppingEnable = ((data >> 8) & 1) != 0;
			channel.synchronization = (data >> 9) & 3;
			channel.choppingDmaWindow = (data >> 16) & 7;
			channel.choppingCpuWindow = (data >> 20) & 7;
			channel.enable = ((data >> 24) & 1) != 0;
			channel.trigger = ((data >> 28) & 1) != 0;
			channel.unknown = (data >> 29) & 3;

			if (channel.id == 6) // OTC DMA hard-codes certain fields
			{
				channel.direction = false;
				channel.decrement = true;
				channel.choppingEnable = false;
				channel.synchronization = 0;
				channel.choppingDmaWindow = 0;
				channel.choppingCpuWindow = 0;
				channel.unknown &= ~1U;
			}

			channel.state = .Idle;
			channel.chainLength = 0;
			if (channel.masterEnable && channel.enable) mEnabledMask |= (uint8)(1 << (int)channel.id);
			else mEnabledMask &= (uint8)~(1 << (int)channel.id);
			mRunningMask &= (uint8)~(1 << (int)channel.id);

			for (int i < 7)
			{
				if (mChannels[mChannelsByPriority[i]].Kick()) break;
			}

			return;
		}
	}
}
