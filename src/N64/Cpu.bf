// Ported from ares (ISC license), ares/n64/cpu/{cpu.cpp,cpu.hpp,exceptions.cpp,context.cpp} (NEC VR4300, interpreter path)
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
//
// The CPU runs as the only real fiber Thread; vi/ai/rsp/rdp/pif/queue are driven synchronously through IBus.OnSynchronize.
// Files: Cpu.bf (this: state, power, main loop, count/interrupts, pipeline, exceptions, context), CpuMemory.bf (segments,
// devirtualize, I/D caches, TLB lookup), CpuIpu.bf (integer ops), CpuScc.bf (COP0), CpuFpu.bf (COP1, COP2), CpuDecoder.bf.
using System;

namespace BeefEmu.N64;

public class Cpu : IThreadMain, ICpu
{
	// System::frequency() = 93.75 MHz * 2 (all step() counts are in half-cycles, like ares)
	public const double Frequency = 93'750'000.0 * 2.0;
	public const uint64 CountMask = (1UL << 33) - 1;

	public Thread mThread;
	Scheduler mSched;
	IBus mBus;

	// public architectural state (same names as ares)
	public CpuIpu ipu;
	public CpuScc scc;
	public CpuFpu fpu;
	public CpuContext context;
	public CpuTlb tlb;
	public uint64 cop2Latch;

	// ares: s64 countClock
	int64 mCountClock;

	// pipeline (ares CPU::Pipeline)
	uint64 mPipePc;     // pc after current instruction
	uint64 mPipeNextPc; // pc after next instruction
	uint32 mPipeState;  // current branch state
	uint32 mPipeNState; // next branch state
	const uint32 PipeEndBlock = 1;
	const uint32 PipeDelaySlot = 2;

	uint32 mRandom = 0x2545F491;

	public this(Scheduler sched, IBus bus)
	{
		mSched = sched;
		mBus = bus;
		mThread = new Thread(sched, this);
		for (int i = 0; i < 4; i++) tlb.cacheIndex[i] = -1;
	}

	public ~this()
	{
		delete mThread;
	}

	// ---------------------------------------------------------------------------------------------------------------
	// cpu.cpp

	// Thread entry point (ares CPU::main without the GDB hooks)
	public void Main()
	{
		while (!mBus.FrameRefreshed)
		{
			if (Instruction()) Synchronize();
		}
		mBus.FrameRefreshed = false;
	}

	public void ForceSynchronize()
	{
		// ares: jitClockTarget = 0; only used by the recompiler. The interpreter synchronizes after every instruction.
	}

	// Thread::step with scalar = 1 (see Power)
	[Inline] public void Step(uint32 clocks)
	{
		mThread.mClock += clocks;
	}

	public int64 Clock => (int64)mThread.mClock;
	public uint64 Pc => ipu.pc;

	// ares: pendingCount() / effectiveCount()
	uint64 PendingCount => (uint64)((int64)mThread.mClock - mCountClock) >> 1;
	uint64 EffectiveCount => (scc.count + PendingCount) & CountMask;

	void StepCount(uint64 clocks)
	{
		if (clocks == 0) return;
		uint64 remaining = (scc.compare - scc.count) & CountMask;
		if (remaining != 0 && clocks >= remaining) SetInterruptPending(CpuInterrupt.Timer, true);
		scc.count = (scc.count + clocks) & CountMask;
	}

	void FlushCount()
	{
		uint64 clocks = PendingCount;
		mCountClock += (int64)(clocks << 1);
		StepCount(clocks);
	}

	// ares CPU::synchronize; the other threads (vi, ai, rsp, rdp, pif) and the event queue are advanced by IBus.OnSynchronize.
	void Synchronize()
	{
		int64 clocks = (int64)mThread.mClock;
		int64 counted = mCountClock;
		mThread.mClock = 0;
		mCountClock = 0;

		// the rest of the machine (and the host fiber) must see the default FPU rounding mode
		bool restore = fpu.csr.roundMode != 0;
		if (restore) FenvSetRound(0);
		mBus.OnSynchronize(clocks);
		if (restore) FenvSetRound(fpu.csr.roundMode);

		StepCount((uint64)(clocks - counted) >> 1);
	}

	public void SetInterruptPending(int bit, bool value)
	{
		if (value) scc.cause.interruptPending |= (uint8)(1 << bit);
		else scc.cause.interruptPending &= (uint8)~(1 << bit);
		InterruptPoll();
	}

	public void SetSysadFrozen(bool frozen) { scc.sysadFrozen = frozen; }
	public void SetNmiPending(bool pending) { scc.nmiPending = pending; }

	void InterruptPoll()
	{
		if ((scc.cause.interruptPending & scc.status.interruptMask) != 0)
		{
			if (scc.status.interruptEnable && !scc.status.exceptionLevel && !scc.status.errorLevel)
				ForceSynchronize();
		}
	}

	// Executes one instruction (or takes one interrupt/NMI/frozen cycle). Returns true if the CPU should synchronize.
	[DisableChecks] public bool Instruction()
	{
		if ((scc.cause.interruptPending & scc.status.interruptMask) != 0)
		{
			if (scc.status.interruptEnable && !scc.status.exceptionLevel && !scc.status.errorLevel)
			{
				Step(1 * 2);
				ExcInterrupt();
				return true;
			}
		}

		if (scc.nmiPending)
		{
			Step(1 * 2);
			ExcNmi();
			return true;
		}
		if (scc.sysadFrozen)
		{
			Step(1 * 2);
			return true;
		}

		uint32 data;
		uint64 pc = ipu.pc;
		if (pc - 0xffff'ffff'8000'0000UL <= 0x03ef'ffffUL && (pc & 3) == 0 && context.bigEndian)
		{
			// inlined fast path of Devirtualize + Fetch + IcacheFetch for kseg0 RDRAM (cached, aligned)
			mThread.mClock += 2;
			uint32 paddr = (uint32)pc & 0x3eff'ffff;
			int line = (int)((pc >> 5) & 0x1ff);
			uint32 tk = mIcTag[line];
			if ((tk & 1) == 0 || (tk & ~1U) != (paddr & ~0x0000'0fffU)) IcacheFill(line, paddr);
			data = mIcWords[line * 8 + (int)((paddr >> 2) & 7)];
		}
		else
		{
			PhysAccess access = Devirtualize(pc, 4, false);
			if (!access.found) return true;
			data = Fetch(access);
		}
		PipeBegin();
		DecoderEXECUTE(data);
		ipu.r[0] = 0; // instructionEpilogue
		PipeEnd();
		return true;
	}

	// ares CPU::power
	public void Power(bool reset)
	{
		// Thread::reset(): the system creates the CPU thread with the system frequency
		mThread.Create(Frequency);
		// ares' n64 core has its own trivial Thread (clock += clocks, no scalar): clock units are CPU half-cycles
		mThread.mScalar = 1;
		mCountClock = 0;

		context.bigEndian = true;
		context.mode = 0; // Kernel
		context.bits = 64;
		for (int i = 0; i < 8; i++) context.segment[i] = CpuSegment.Unused;
		IcachePower();
		DcachePower();
		for (int i = 0; i < CpuTlb.Entries; i++)
		{
			tlb.entry[i] = default;
			tlb.entry[i].Synchronize();
		}
		tlb.physicalAddress = 0;
		for (int i = 0; i < 32; i++) ipu.r[i] = 0;
		ipu.lo = 0;
		ipu.hi = 0;
		ipu.r[29] = 0xffff'ffff'a400'1ff0UL; // stack pointer
		SetPc(0xffff'ffff'bfc0'0000UL);
		scc.Reset();
		for (int i = 0; i < 32; i++) fpu.r[i] = 0;
		fpu.csr = default;
		cop2Latch = 0;
		FenvSetRound(0);
		mSoftExc = 0;
		SetContextMode();
	}

	// ---------------------------------------------------------------------------------------------------------------
	// pipeline (ares CPU::Pipeline)

	public void SetPc(uint64 address)
	{
		ipu.pc = mPipePc = address;
		mPipeNextPc = address + 4;
		mPipeState = mPipeNState = 0;
	}

	[Inline] bool InDelaySlot => (mPipeState & PipeDelaySlot) != 0;
	[Inline] void PipeBranch(uint64 address) { mPipeNextPc = address; mPipeNState |= PipeDelaySlot | PipeEndBlock; }
	[Inline] void PipeNoBranch() { mPipeNState |= PipeDelaySlot; }
	[Inline] void PipeException() { mPipeState |= PipeEndBlock; }
	[Inline] void PipeSkip() { mPipePc += 4; mPipeNextPc = mPipePc + 4; mPipeState |= PipeEndBlock; }
	[Inline] void PipeBegin() { mPipeNState = 0; mPipePc = mPipeNextPc; mPipeNextPc += 4; }
	[Inline] void PipeEnd() { mPipeState = mPipeNState; ipu.pc = mPipePc; }

	// ---------------------------------------------------------------------------------------------------------------
	// context.cpp

	void SetContextMode()
	{
		uint32 mode = (uint32)scc.status.privilegeMode;
		if (mode > 2) mode = 2;
		if (scc.status.exceptionLevel) mode = 0;
		if (scc.status.errorLevel) mode = 0;
		context.mode = mode;

		switch (mode)
		{
		case 0: // Kernel
			context.bigEndian = scc.configuration.bigEndian;
			context.bits = scc.status.kernelExtendedAddressing ? 64 : 32;
		case 1: // Supervisor
			context.bigEndian = scc.configuration.bigEndian;
			context.bits = scc.status.supervisorExtendedAddressing ? 64 : 32;
		default: // User
			context.bigEndian = scc.configuration.bigEndian != scc.status.reverseEndian;
			context.bits = scc.status.userExtendedAddressing ? 64 : 32;
		}

		if (context.bits == 32)
		{
			context.physMask = 0x1fff'ffff;
			context.segment[0] = CpuSegment.Mapped;
			context.segment[1] = CpuSegment.Mapped;
			context.segment[2] = CpuSegment.Mapped;
			context.segment[3] = CpuSegment.Mapped;
			switch (mode)
			{
			case 0:
				context.segment[4] = CpuSegment.Cached;
				context.segment[5] = CpuSegment.Direct;
				context.segment[6] = CpuSegment.Mapped;
				context.segment[7] = CpuSegment.Mapped;
			case 1:
				context.segment[4] = CpuSegment.Unused;
				context.segment[5] = CpuSegment.Unused;
				context.segment[6] = CpuSegment.Mapped;
				context.segment[7] = CpuSegment.Unused;
			default:
				context.segment[4] = CpuSegment.Unused;
				context.segment[5] = CpuSegment.Unused;
				context.segment[6] = CpuSegment.Unused;
				context.segment[7] = CpuSegment.Unused;
			}
			return;
		}

		// bits == 64
		context.physMask = 0x7fff'ffff;
		for (int n = 0; n < 8; n++)
		{
			switch (mode)
			{
			case 0: context.segment[n] = CpuSegment.Kernel64;
			case 1: context.segment[n] = CpuSegment.Supervisor64;
			default: context.segment[n] = CpuSegment.User64;
			}
		}
	}

	[Inline] bool KernelMode => context.mode == 0;
	[Inline] bool LittleEndian => !context.bigEndian;

	// ---------------------------------------------------------------------------------------------------------------
	// exceptions.cpp

	void ExcTrigger(uint32 code, uint32 coprocessor = 0, bool tlbMiss = false)
	{
		uint64 vectorBase = !scc.status.vectorLocation ? 0xffff'ffff'8000'0000UL : 0xffff'ffff'bfc0'0200UL;

		uint16 vectorOffset = 0x0180;
		if (tlbMiss)
		{
			// use special vector offset for TLB load/store miss exceptions when EXL=0
			if (!scc.status.exceptionLevel)
			{
				if (context.bits == 32) vectorOffset = 0x0000;
				if (context.bits == 64) vectorOffset = 0x0080;
			}
		}

		if (!scc.status.exceptionLevel)
		{
			scc.epc = ipu.pc;
			scc.status.exceptionLevel = true;
			scc.cause.exceptionCode = (uint8)(code & 31);
			scc.cause.coprocessorError = (uint8)(coprocessor & 3);
			scc.cause.branchDelay = InDelaySlot;
			if (scc.cause.branchDelay) scc.epc -= 4;
		}
		else
		{
			scc.cause.exceptionCode = (uint8)(code & 31);
			scc.cause.coprocessorError = (uint8)(coprocessor & 3);
		}

		SetPc(vectorBase + vectorOffset);
		PipeException(); // todo (ares): only call this between instruction prologue/epilogue
		SetContextMode();
	}

	void ExcInterrupt()               { ExcTrigger(0); }
	void ExcTlbModification()         { ExcTrigger(1); }
	void ExcTlbLoadInvalid()          { ExcTrigger(2, 0, false); }
	void ExcTlbLoadMiss()             { ExcTrigger(2, 0, true); }
	void ExcTlbStoreInvalid()         { ExcTrigger(3, 0, false); }
	void ExcTlbStoreMiss()            { ExcTrigger(3, 0, true); }
	void ExcAddressLoad()             { ExcTrigger(4); }
	void ExcAddressStore()            { ExcTrigger(5); }
	void ExcBusInstruction()          { ExcTrigger(6); }
	void ExcBusData()                 { ExcTrigger(7); }
	void ExcSystemCall()              { ExcTrigger(8); }
	void ExcBreakpoint()              { ExcTrigger(9); }
	void ExcReservedInstruction()     { ExcTrigger(10); }
	void ExcReservedInstructionCop2() { ExcTrigger(10, 2); }
	void ExcCoprocessor0()            { ExcTrigger(11, 0); }
	void ExcCoprocessor1()            { ExcTrigger(11, 1); }
	void ExcCoprocessor2()            { ExcTrigger(11, 2); }
	void ExcCoprocessor3()            { ExcTrigger(11, 3); }
	void ExcArithmeticOverflow()      { ExcTrigger(12); }
	void ExcTrap()                    { ExcTrigger(13); }
	void ExcFloatingPoint()           { ExcTrigger(15); }
	void ExcWatchAddress()            { ExcTrigger(23); }

	void ExcNmi()
	{
		scc.status.vectorLocation = true;
		scc.status.tlbShutdown = false;
		scc.status.softReset = false;
		scc.status.errorLevel = true;
		scc.epcError = ipu.pc;
		SetPc(0xffff'ffff'bfc0'0000UL);
	}
}
