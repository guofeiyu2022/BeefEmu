// Ported from ares (ISC license), ares/n64/rsp/{rsp.cpp,rsp.hpp,dma.cpp,io.cpp}: Reality Signal Processor (interpreter path).
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
//
// Files: Rsp.bf (this: state, power, main loop, dual-issue pipeline model, DMA, SP registers), RspDecoder.bf (decoder*, OpInfo),
// RspIpu.bf (scalar unit + COP0 + DMEM access), RspVpu.bf (vector unit, LWC2/SWC2, COP2).
// The RSP is not a fiber: N64System.OnSynchronize calls Main(); mClock is in CPU half-cycle units like ares' Thread::clock.
// Differences from ares: recompiler, debugger, disassembler, emux (XDETECT & co are no-ops outside homebrew mode) and
// serialization are not ported; the VU uses the SISD reference code (VCL with the carry fixed to what the SIMD path computes).
using System;

namespace BeefEmu.N64;

class Rsp
{
	struct Regs
	{
		public bool pbusRegion;
		public uint32 pbusAddress; // n12
		public uint32 dramAddress; // n24
		public uint32 length;      // n12
		public uint32 skip;        // n12
		public uint32 count;       // n8
	}

	// RSP::OpInfo (decoder.cpp)
	public struct OpInfo
	{
		public uint32 flags;
		public uint32 vfake;
		public uint32 rUse, rDef;
		public uint32 vUse, vDef;
		public uint32 vcUse, vcDef;
	}

	public const uint32 OpLoad = 1 << 0;
	public const uint32 OpStore = 1 << 1;
	public const uint32 OpBranch = 1 << 2;
	public const uint32 OpVector = 1 << 3;
	public const uint32 OpVNopGroup = 1 << 4;
	public const uint32 OpBypass = 1 << 5;

	N64System mSys;
	public int64 mClock;

	// DMEM: 4 KiB of bytes in logical (big-endian) order; IMEM: 4 KiB as logical big-endian words
	public uint8[4096] mDmem;
	public uint32[1024] mImem;
	uint8* mDm;

	Regs mPending, mCurrent;
	bool mBusyRead, mBusyWrite, mFullRead, mFullWrite;
	int64 mDmaClock;

	// status (RSP::Status)
	public bool mSemaphore;
	public bool mHalted = true;
	public bool mBroken;
	public bool mFull;
	public bool mSingleStep; // ares stores it but never acts on it
	public bool mInterruptOnBreak;
	public bool[8] mSignal;

	// ipu
	public uint32[32] mR;
	public uint32 mPc; // ipu.pc (12 bits)

	// branch (RSP::Branch)
	uint32 mBrPc, mBrNextPc, mBrState, mBrNState;
	const uint32 BrEndBlock = 1;
	const uint32 BrDelaySlot = 2;

	// instruction word being executed (pipeline.instruction)
	uint32 mOp;

	// pipeline model (RSP::Pipeline): the three previous stages (previous[0..2]) and singleIssue persist between instructions;
	// clocks and the current stage live in locals of Instruction()
	struct PipeState
	{
		public uint32 r0, r1, r2; // previous[n].rWrite
		public uint32 v0, v1, v2; // previous[n].vWrite
		public bool l0, l1, l2;   // previous[n].load
		public bool single;       // singleIssue
	}
	struct PipeCur
	{
		public uint32 rRead, rWrite, vRead, vWrite;
		public bool load, store, branch;
	}
	PipeState mPipe;

	// decoded OpInfo per IMEM word, filled lazily; invalidated on IMEM writes
	OpInfo[1024] mOps;
	bool[1024] mOpValid;

	// diagnostics (not in ares)
	public int64 mInstrCount;       // instructions executed (dual issued ones count separately)
	public int64 mCycleCount;       // pipeline clocks / 3 while running
	public int64 mInvalidCount;     // INVALID (non-SPECIAL) opcodes executed
	public int64 mSpecialInvalidCount;
	public uint32 mInvalidFirstPc, mInvalidFirstOp;
	public int64 mBreakCount;
	public int64 mStartCount;       // halted -> running transitions
	public int64 mDpcWrites;        // MTC0 to DPC registers
	public int64 mDmaCount;
	public int64 mLastStartFrame;
	public uint32 mLastStartPc;
	public uint32[16] mLastTask;    // OSTask header (DMEM 0xFC0..0xFFF) at the last start
	public int64[8] mTaskTypes;    // OSTask type word at DMEM 0xFC0 when the RSP is started (index 7 = other)

	public this(N64System sys)
	{
		mSys = sys;
		mDm = &mDmem[0];
		InitTables();
	}

	// Thread::step (units: half-cycles)
	[DisableChecks, Inline] public void Step(uint32 clocks) { mClock += clocks; }

	public void Power()
	{
		mClock = 0;
		for (int i < 4096) mDmem[i] = 0;
		for (int i < 1024) { mImem[i] = 0; mOpValid[i] = false; }
		mPending = default;
		mCurrent = default;
		mBusyRead = mBusyWrite = mFullRead = mFullWrite = false;
		mDmaClock = 0;
		mSemaphore = false;
		mHalted = true;
		mBroken = false;
		mFull = false;
		mSingleStep = false;
		mInterruptOnBreak = false;
		for (int i < 8) mSignal[i] = false;
		for (int i < 32) mR[i] = 0;
		mPc = 0;
		BranchSetPc(0);
		mOp = 0;

		mPipe = default;

		for (int i < 8) mTaskTypes[i] = 0;
		mInstrCount = 0; mCycleCount = 0; mInvalidCount = 0; mSpecialInvalidCount = 0;
		mInvalidFirstPc = 0; mInvalidFirstOp = 0; mBreakCount = 0; mStartCount = 0; mDpcWrites = 0; mDmaCount = 0;

		PowerVpu();
	}

	bool DmaBusyAny => mBusyRead || mBusyWrite;
	bool DmaFullAny => mFullRead || mFullWrite;

	// ---- memory helpers (aligned, like Memory::Writable::read<Word>) ----
	public uint32 DmemWord(uint32 a)
	{
		let p = mDm + (a & 0xffc);
		return ((uint32)p[0] << 24) | ((uint32)p[1] << 16) | ((uint32)p[2] << 8) | p[3];
	}
	public void SetDmemWord(uint32 a, uint32 v)
	{
		let p = mDm + (a & 0xffc);
		p[0] = (uint8)(v >> 24); p[1] = (uint8)(v >> 16); p[2] = (uint8)(v >> 8); p[3] = (uint8)v;
	}
	public uint32 ImemWord(uint32 a) => mImem[(a & 0xffc) >> 2];
	public void SetImemWord(uint32 a, uint32 v)
	{
		let i = (a & 0xffc) >> 2;
		mImem[i] = v;
		mOpValid[i] = false;
	}

	// ---- RSP::Branch ----
	void BranchSetPc(uint32 address)
	{
		mBrPc = address & 0xfff;
		mBrNextPc = (address + 4) & 0xfff;
		mBrState = 0;
		mBrNState = 0;
	}

	// ---- RSP::Pipeline ----
	[DisableChecks, Inline] static void PipeStall(ref PipeState p, ref uint32 clocks)
	{
		p.l2 = p.l1; p.r2 = p.r1; p.v2 = p.v1;
		p.l1 = p.l0; p.r1 = p.r0; p.v1 = p.v0;
		p.l0 = false; p.r0 = 0; p.v0 = 0;
		clocks += 3;
	}

	[DisableChecks, Inline] static void PipeIssue(ref PipeCur c, OpInfo* op)
	{
		c.rRead |= op.rUse;
		if ((op.flags & OpBypass) == 0) c.rWrite |= op.rDef & ~1U; // zero register can't be written
		c.vRead |= op.vUse;
		c.vWrite |= op.vDef;
		if ((op.flags & OpLoad) != 0) c.load = true;
		if ((op.flags & OpStore) != 0) c.store = true;
		if ((op.flags & OpBranch) != 0) c.branch = true;
	}

	[DisableChecks, Inline] static void PipeEnd(ref PipeState p, ref PipeCur c, ref uint32 clocks)
	{
		// readGPR(current.rRead)
		if ((c.rRead & p.r0) != 0) { PipeStall(ref p, ref clocks); PipeStall(ref p, ref clocks); }
		else if ((c.rRead & p.r1) != 0) PipeStall(ref p, ref clocks);
		// readVR(current.vRead)
		if ((c.vRead & p.v0) != 0) { PipeStall(ref p, ref clocks); PipeStall(ref p, ref clocks); PipeStall(ref p, ref clocks); }
		else if ((c.vRead & p.v1) != 0) { PipeStall(ref p, ref clocks); PipeStall(ref p, ref clocks); }
		else if ((c.vRead & p.v2) != 0) PipeStall(ref p, ref clocks);
		if (c.store) { while (p.l1) PipeStall(ref p, ref clocks); }
		p.single = c.branch;

		p.l2 = p.l1; p.r2 = p.r1; p.v2 = p.v1;
		p.l1 = p.l0; p.r1 = p.r0; p.v1 = p.v0;
		p.l0 = c.load; p.r0 = c.rWrite; p.v0 = c.vWrite;
		c = default;
		clocks += 3;
	}

	// RSP::canDualIssue
	[DisableChecks, Inline] static bool CanDualIssue(OpInfo* op0, OpInfo* op1)
	{
		if (((op0.flags ^ op1.flags) & OpVector) == 0) return false; // must be one SU and one VU
		if ((op0.vDef & (op1.vUse | op1.vDef)) != 0) return false;   // second op cannot read/write vector registers written by the first
		if ((op0.vcDef & (op1.vcUse | op1.vcDef)) != 0) return false;
		// certain instructions conflict due to "fake" uses from misinterpreted fields
		if ((((op0.flags | ~op1.flags) & OpVNopGroup) != 0) && (op0.vDef & op1.vfake) != 0) return false;
		return true;
	}

	// instructionBranchEpilogue + the r0 clear of instructionEpilogue<0>
	[DisableChecks, Inline] void Epilogue(ref PipeState p, ref uint32 clocks)
	{
		mR[0] = 0;
		if ((mBrState & BrDelaySlot) != 0)
		{
			PipeStall(ref p, ref clocks);
			if ((mBrPc & 4) != 0) p.single = true;
		}
		mBrState = mBrNState; // branch.end()
		mPc = mBrPc;
	}

	[DisableChecks, Inline] OpInfo* OpAt(uint32 wordIndex)
	{
		if (!mOpValid[wordIndex])
		{
			mOps[wordIndex] = DecodeExecute(mImem[wordIndex]);
			mOpValid[wordIndex] = true;
		}
		return &mOps[wordIndex];
	}

	// RSP::main()
	[DisableChecks] public void Main()
	{
		while (mClock < 0)
		{
			int64 clock = mClock;

			if (mHalted)
			{
				Step(128);
			}
			else
			{
				Instruction();
			}

			if (mBusyRead || mBusyWrite) DmaStep((uint32)(mClock - clock));
		}
	}

	// RSP::instruction() (interpreter branch)
	[DisableChecks] void Instruction()
	{
		uint32 idx0 = (mPc & 0xffc) >> 2;
		uint32 word0 = mImem[idx0];
		mOp = word0;                                   // instructionPrologue
		mBrNState = 0; mBrPc = mBrNextPc; mBrNextPc = (mBrPc + 4) & 0xfff; // branch.begin()
		uint32 clocks = 0;                             // pipeline.begin()
		PipeState p = mPipe;
		PipeCur cur = default;
		OpInfo* op0 = OpAt(idx0);
		PipeIssue(ref cur, op0);
		Execute();
		mInstrCount++;

		if (!p.single && (op0.flags & OpBranch) == 0)
		{
			uint32 idx1 = ((mPc + 4) & 0xffc) >> 2;
			OpInfo* op1 = OpAt(idx1);
			if (CanDualIssue(op0, op1))
			{
				Epilogue(ref p, ref clocks);
				mOp = mImem[idx1];
				mBrNState = 0; mBrPc = mBrNextPc; mBrNextPc = (mBrPc + 4) & 0xfff;
				PipeIssue(ref cur, op1);
				Execute();
				mInstrCount++;
			}
		}

		PipeEnd(ref p, ref cur, ref clocks);
		Epilogue(ref p, ref clocks);
		mPipe = p;

		Step(clocks);
		mCycleCount += clocks / 3;
	}

	// ---- dma.cpp ----
	void DmaQueue(uint32 clocks, bool fromCpu)
	{
		mDmaClock = fromCpu ? (mClock - mSys.mCpu.Clock) - clocks : -(int64)clocks; // ares: (Thread::clock - thread.clock) - clocks, thread == this for RSP-internal calls
	}

	[DisableChecks] void DmaStep(uint32 clocks)
	{
		if (DmaBusyAny)
		{
			mDmaClock += clocks;
			if (mDmaClock >= 0)
			{
				DmaTransferStep();
			}
		}
	}

	void DmaTransferStart(bool fromCpu)
	{
		if (DmaBusyAny) return;
		if (DmaFullAny)
		{
			mCurrent = mPending;
			if (mFullRead) mSys.mRdp.GpuBeforeRamRead(mCurrent.dramAddress & 0x7f'ffff, (mCurrent.length + 8 + mCurrent.skip) * (mCurrent.count + 1));
			mBusyRead = mFullRead;
			mBusyWrite = mFullWrite;
			mFullRead = false;
			mFullWrite = false;
			DmaQueue((mCurrent.length + 8) / 8 * 3, fromCpu);
		}
	}

	void DmaTransferStep()
	{
		let ram = mSys.mRdram;
		mDmaCount++;
		if (mBusyRead)
		{
			for (uint32 i = 0; i <= mCurrent.length; i += 8)
			{
				if (mCurrent.pbusRegion)
				{
					uint64 data = ram.Read(Sz.Dual, mCurrent.dramAddress, .SP_DMA);
					SetImemWord(mCurrent.pbusAddress + 0, (uint32)(data >> 32));
					SetImemWord(mCurrent.pbusAddress + 4, (uint32)data);
				}
				else
				{
					uint32 dataLo = (uint32)ram.Read(Sz.Word, mCurrent.dramAddress + 0, .SP_DMA);
					uint32 dataHi = (uint32)ram.Read(Sz.Word, mCurrent.dramAddress + 4, .SP_DMA);
					SetDmemWord(mCurrent.pbusAddress + 0, dataLo);
					SetDmemWord(mCurrent.pbusAddress + 4, dataHi);
				}
				mCurrent.dramAddress = (mCurrent.dramAddress + 8) & 0xff'ffff;
				mCurrent.pbusAddress = (mCurrent.pbusAddress + 8) & 0xfff;
			}
		}
		if (mBusyWrite)
		{
			for (uint32 i = 0; i <= mCurrent.length; i += 8)
			{
				if (mCurrent.pbusRegion)
				{
					uint64 data = (uint64)ImemWord(mCurrent.pbusAddress) << 32 | ImemWord(mCurrent.pbusAddress + 4);
					ram.Write(Sz.Dual, mCurrent.dramAddress, data, .SP_DMA);
				}
				else
				{
					uint32 dataLo = DmemWord(mCurrent.pbusAddress + 0);
					uint32 dataHi = DmemWord(mCurrent.pbusAddress + 4);
					ram.Write(Sz.Word, mCurrent.dramAddress + 0, dataLo, .SP_DMA);
					ram.Write(Sz.Word, mCurrent.dramAddress + 4, dataHi, .SP_DMA);
				}
				mCurrent.dramAddress = (mCurrent.dramAddress + 8) & 0xff'ffff;
				mCurrent.pbusAddress = (mCurrent.pbusAddress + 8) & 0xfff;
			}
		}

		if (mCurrent.count != 0)
		{
			mCurrent.count = (mCurrent.count - 1) & 0xff;
			mCurrent.dramAddress = (mCurrent.dramAddress + mCurrent.skip) & 0xff'ffff;
			DmaQueue((mCurrent.length + 8) / 8 * 3, false);
		}
		else
		{
			mBusyRead = false;
			mBusyWrite = false;
			mCurrent.length = 0xFF8;
			DmaTransferStart(false);
		}
	}

	// ---- io.cpp ----
	public uint32 ReadWord(uint32 address)
	{
		if (address <= 0x0403'ffff)
		{
			if ((address & 0x1000) != 0) return ImemWord(address);
			else return DmemWord(address);
		}
		return IoRead(address);
	}

	// CPU-side register access (thread != this)
	public uint32 IoRead(uint32 addressIn) => IoReadT(addressIn);
	public void IoWrite(uint32 addressIn, uint32 data) { IoWriteT(addressIn, data, true); }

	// MFC0 / MTC0 from the RSP itself (thread == this)
	public uint32 IoReadFromRsp(uint32 addressIn) => IoReadT(addressIn);
	public void IoWriteFromRsp(uint32 addressIn, uint32 data) { IoWriteT(addressIn, data, false); }

	uint32 IoReadT(uint32 addressIn)
	{
		let address = (addressIn & 0x1f) >> 2;
		uint32 data = 0;

		switch (address)
		{
		case 0: // SP_PBUS_ADDRESS
			data = mCurrent.pbusAddress & 0xfff;
			if (mCurrent.pbusRegion) data |= 1 << 12;
		case 1: // SP_DRAM_ADDRESS
			data = mCurrent.dramAddress & 0xff'ffff;
		case 2, 3: // SP_READ_LENGTH or SP_WRITE_LENGTH
			data = (mCurrent.length & 0xfff) | (mCurrent.count & 0xff) << 12 | (mCurrent.skip & 0xfff) << 20;
		case 4: // SP_STATUS
			if (mHalted) data |= 1 << 0;
			if (mBroken) data |= 1 << 1;
			if (DmaBusyAny) data |= 1 << 2;
			if (DmaFullAny) data |= 1 << 3;
			if (mFull) data |= 1 << 4;
			if (mSingleStep) data |= 1 << 5;
			if (mInterruptOnBreak) data |= 1 << 6;
			for (int i < 8) if (mSignal[i]) data |= 1U << (7 + i);
			mSys.mCpu.ForceSynchronize();
		case 5: // SP_DMA_FULL
			if (DmaFullAny) data |= 1;
		case 6: // SP_DMA_BUSY
			if (DmaBusyAny) data |= 1;
		case 7: // SP_SEMAPHORE
			data = mSemaphore ? 1U : 0U;
			mSemaphore = true;
			mSys.mCpu.ForceSynchronize();
		}
		return data;
	}

	public void WriteWord(uint32 address, uint32 data)
	{
		if (address <= 0x0403'ffff)
		{
			if ((address & 0x1000) != 0) SetImemWord(address, data);
			else SetDmemWord(address, data);
			return;
		}
		IoWrite(address, data);
	}

	static bool Bit(uint32 v, int n) => ((v >> n) & 1) != 0;

	void IoWriteT(uint32 addressIn, uint32 data, bool fromCpu)
	{
		let address = (addressIn & 0x1f) >> 2;

		switch (address)
		{
		case 0: // SP_PBUS_ADDRESS
			mPending.pbusAddress = (mPending.pbusAddress & ~0xff8U) | (data & 0xff8);
			mPending.pbusRegion = Bit(data, 12);
		case 1: // SP_DRAM_ADDRESS
			mPending.dramAddress = (mPending.dramAddress & ~0xff'fff8U) | (data & 0xff'fff8);
		case 2: // SP_READ_LENGTH
			mPending.length = (mPending.length & ~0xff8U) | (data & 0xff8);
			mPending.count = (data >> 12) & 0xff;
			mPending.skip = (mPending.skip & ~0xff8U) | (((data >> 23) & 0x1ff) << 3);
			mFullRead = true;
			mFullWrite = false;
			DmaTransferStart(fromCpu);
		case 3: // SP_WRITE_LENGTH
			mPending.length = (mPending.length & ~0xff8U) | (data & 0xff8);
			mPending.count = (data >> 12) & 0xff;
			mPending.skip = (mPending.skip & ~0xff8U) | (((data >> 23) & 0x1ff) << 3);
			mFullWrite = true;
			mFullRead = false;
			DmaTransferStart(fromCpu);
		case 4: // SP_STATUS
			if (Bit(data, 0) && !Bit(data, 1))
			{
				if (mHalted)
				{
					mStartCount++;
					uint32 taskType = DmemWord(0xfc0); // OSTask.t.type: 1 = graphics, 2 = audio
					mTaskTypes[taskType < 7 ? (int)taskType : 7]++;
					mLastStartFrame = mSys.mFrameCounter;
					mLastStartPc = mPc;
					for (uint32 i < 16) mLastTask[i] = DmemWord(0xfc0 + i * 4);
				}
				mHalted = false;
			}
			if (Bit(data, 1) && !Bit(data, 0)) mHalted = true;
			if (Bit(data, 2)) mBroken = false;
			if (Bit(data, 3) && !Bit(data, 4)) mSys.mMi.Lower(.SP);
			if (Bit(data, 4) && !Bit(data, 3)) mSys.mMi.Raise(.SP);
			if (Bit(data, 5) && !Bit(data, 6)) mSingleStep = false;
			if (Bit(data, 6) && !Bit(data, 5)) mSingleStep = true;
			if (Bit(data, 7) && !Bit(data, 8)) mInterruptOnBreak = false;
			if (Bit(data, 8) && !Bit(data, 7)) mInterruptOnBreak = true;
			for (int i < 8)
			{
				if (Bit(data, 9 + i * 2) && !Bit(data, 10 + i * 2)) mSignal[i] = false;
				if (Bit(data, 10 + i * 2) && !Bit(data, 9 + i * 2)) mSignal[i] = true;
			}
			mSys.mCpu.ForceSynchronize();
		case 7: // SP_SEMAPHORE
			mSemaphore = false;
			mSys.mCpu.ForceSynchronize();
		}
	}

	// RSP::Status (0x04080000): SP_PC_REG, SP_IBIST
	public uint32 StatusReadWord(uint32 addressIn)
	{
		let address = (addressIn & 0x1f) >> 2;
		uint32 data = 0;
		if (address == 0)
		{
			// SP_PC_REG
			if (mHalted) data = mPc & 0xfff;
			else data = mSys.Rand() & 0xfff;
		}
		return data;
	}

	public void StatusWriteWord(uint32 addressIn, uint32 data)
	{
		let address = (addressIn & 0x1f) >> 2;
		if (address == 0)
		{
			mPc = (data & 0xfff) & ~3U;
			BranchSetPc(mPc);
		}
	}
}
