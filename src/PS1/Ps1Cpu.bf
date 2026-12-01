// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
// Port of ares/ps1/cpu (LSI CoreWare CW33300, MIPS R3000A) including the GTE (COP2), instruction cache,
// write queue and the bus transaction timing model. Interpreter only.
using System;

namespace BeefEmu.PS1;

struct IcLine
{
	public uint32[4] words;
	public uint32 tag;
	public uint8 valid;
}

class InstructionCache
{
	const uint32 TagMask = 0xfffffff0;
	Cpu mCpu;
	Ps1 mSys;
	public IcLine[256] mLines;

	public this(Cpu cpu, Ps1 sys) { mCpu = cpu; mSys = sys; }

	public uint32 Fetch(uint32 address)
	{
		var line = ref mLines[(address >> 4) & 0xff];
		uint32 word = (address >> 2) & 3;
		if (line.tag == (address & TagMask) && (line.valid & (1U << (int)word)) != 0)
		{
			mCpu.Step(1);
			return line.words[word];
		}
		return FetchSlow(address);
	}

	uint32 FetchSlow(uint32 address)
	{
		var line = ref mLines[(address >> 4) & 0xff];
		uint32 word = (address >> 2) & 3;
		uint32 tag = address & TagMask;
		bool tagMatch = line.tag == tag;
		if (!tagMatch || (line.valid & (1U << (int)word)) == 0)
		{
			if (!tagMatch) line.valid = 0;
			uint32 start = address & ~3U;
			uint32 size = (uint32)Sz.Word * (4 - word);
			if ((address & 0x1fffffff) <= 0x007fffff)
			{
				mCpu.BeginBusTransaction(start, size);
				uint32 baseAddr = (address & ~0xfU) & mCpu.mRam.mMaskWord;
				uint32* src = (uint32*)(&mCpu.mRam.mData[baseAddr]);
				for (uint32 index = word; index < 4; index++) line.words[index] = src[index];
				mCpu.EndBusTransaction();
			}
			if ((address & 0x1fffffff) >= 0x1fc00000)
			{
				mCpu.BeginBusTransaction(start, size);
				for (uint32 index = word; index < 4; index++)
					line.words[index] = mSys.mBios.ReadWord((address & ~0xfU) | (index << 2));
				mCpu.EndBusTransaction();
			}
			if ((address & 0x1fffffff) > 0x007fffff && (address & 0x1fffffff) < 0x1fc00000)
			{
				mCpu.BeginBusTransaction(start, size);
				for (uint32 index = word; index < 4; index++)
					line.words[index] = mSys.mBus.Read(Sz.Word, ((address & ~0xfU) | (index << 2)) & 0x1fffffff);
				mCpu.EndBusTransaction();
			}
			for (uint32 index = word; index < 4; index++) line.valid |= (uint8)(1U << (int)index);
			line.tag = tag | (line.tag & 2);
		}
		else
		{
			mCpu.Step(1);
		}
		return line.words[(address >> 2) & 3];
	}

	public uint32 Read(uint32 address) => mLines[(address >> 4) & 0xff].words[(address >> 2) & 3];

	public void WriteTag(uint32 address, uint32 data)
	{
		var line = ref mLines[(address >> 4) & 0xff];
		line.tag = (address & TagMask) | (line.tag & 2);
		line.valid = (uint8)(data & 0x0f);
	}

	public void WriteData(uint32 address, uint32 data)
	{
		mLines[(address >> 4) & 0xff].words[(address >> 2) & 3] = data;
	}

	public void Enable(bool enable)
	{
		if (!enable)
			for (int i < 256) mLines[i].tag |= 2;
		else
			for (int i < 256) mLines[i].tag &= ~2U;
	}

	public void Power(bool reset)
	{
		for (int i < 256)
		{
			mLines[i].tag = 1;
			mLines[i].valid = 0;
			for (int w < 4) mLines[i].words[w] = mSys.Rnd();
		}
	}
}

struct WriteQueueEntry
{
	public uint32 address, data, size, lanes;
}

struct DelayLoad
{
	public int target; // register index or -1
	public uint32 source;
}

struct DelayBranch
{
	public bool slot, take;
	public uint32 address;
}

struct SccFrame { public bool interruptEnable, userMode; }

class Cpu : IThreadMain
{
	Ps1 mSys;
	public Thread mThread;
	public RamBlock mRam = new .() ~ delete _;
	public RamBlock mScratchpad = new .() ~ delete _;
	public InstructionCache mIcache;

	// ipu
	public uint32[32] r;
	public uint32 lo, hi;
	public uint32 pb, pc, pd; // previous PC, current PC, next PC

	// write queue
	WriteQueueEntry[4] mWqEntries;
	uint32 mWqHead, mWqCount, mWqRemaining, mWqPage = 0xffffffff;
	bool mWqStalled;
	bool mBusAccess;
	uint32 mBusTransactionClocks;

	// timing
	public uint32 mAccruedCycles;
	public int32 mCyclesUntilForcedSync;
	uint32 mInstructionsSinceYield;
	uint32 mMulDivRemaining;
	public bool mFastBooted;
	const int32 ForceSyncInterval = 1024;
	const int32 RelaxedSyncInterval = 4096;
	const uint32 DmaStallGranularity = 4;

	// pipeline
	uint32 mPipeAddress;
	uint32 mInstruction;

	// delay slots
	DelayLoad[2] mDelayLoad;
	DelayBranch[2] mDelayBranch;
	public uint32 mDelayInterrupt;
	uint8 mBranchPending, mLoadPending;

	// exception
	bool mExcTriggered;

	// breakpoints
	bool mBpActive;
	uint32 mBpLastPC;

	// SCC (COP0)
	public struct SccBreakpoint
	{
		public uint32 addrCode, addrData, maskCode, maskData;
		public bool stAny, stCode, stData, stRead, stWrite, stTrace;
		public uint32 redirection, unknown;
		public bool tCode, tData, tRead, tWrite, tTrace;
		public bool eMaster, eKernel, eUser, eTrap;
	}
	public SccBreakpoint mBp;
	public uint32 mTargetAddress, mBadVirtualAddress;
	public SccFrame[3] mFrame;
	public uint32 mInterruptMask;
	public bool mCacheIsolate, mCacheSwap, mCacheParityZero, mCacheLoadWasData, mCacheParityError;
	public bool mTlbShutdown, mVectorLocation, mReverseEndian;
	public bool mEnCop0, mEnCop1, mEnCop2, mEnCop3;
	public uint32 mCauseExceptionCode, mCauseInterruptPending, mCauseCoprocessorError;
	public bool mCauseBranchTaken, mCauseBranchDelay;
	public uint32 mEpc;

	public Gte mGte;

	public this(Ps1 sys)
	{
		mSys = sys;
		mThread = new Thread(sys.mSched, this);
		mIcache = new InstructionCache(this, sys);
		mGte = new Gte(this);
	}

	public ~this()
	{
		delete mThread;
		delete mIcache;
		delete mGte;
	}

	public bool Active => mThread.Active;

	public void Load()
	{
		mRam.Allocate(2 * 1024 * 1024);
		mScratchpad.Allocate(1024);
		mGte.ConstructTable();
	}

	public bool InterruptsPending()
	{
		return InterruptsPendingMask() != 0;
	}

	public uint32 InterruptsPendingMask()
	{
		uint32 pending = mCauseInterruptPending & mInterruptMask;
		if (pending == 0) return 0;
		if (!mFrame[0].interruptEnable) return 0;
		if (mDelayInterrupt != 0)
		{
			if (--mDelayInterrupt != 0) return 0;
		}
		return pending;
	}

	public uint32 CycleCount => (uint32)(mThread.mClock / mThread.mScalar) + mAccruedCycles;

	public void ResetNextEvent()
	{
		mCyclesUntilForcedSync = mSys.mGpu.PixelAccuracy ? ForceSyncInterval : RelaxedSyncInterval;
	}

	public void SetNextEvent(uint32 clocks)
	{
		if (mCyclesUntilForcedSync <= 0) ResetNextEvent();
		mCyclesUntilForcedSync = Math.Min(mCyclesUntilForcedSync, (int32)Math.Max(1U, clocks));
	}

	public void IoSynchronize() { Synchronize(); }

	public void WaitDMA()
	{
		while (mSys.mDma.Active)
		{
			Step(Math.Min(DmaStallGranularity, mSys.mDma.CpuReleaseWindow()));
			Synchronize();
		}
	}

	public void Idle(uint32 clocksIn = 0)
	{
		while ((mWqCount | mWqRemaining) != 0)
		{
			Step(mWqRemaining != 0 ? mWqRemaining : 1);
		}
		uint32 clocks = clocksIn;
		if (clocks == 0)
		{
			clocks = mCyclesUntilForcedSync > 0 ? (uint32)mCyclesUntilForcedSync : (uint32)(mSys.mGpu.PixelAccuracy ? ForceSyncInterval : RelaxedSyncInterval);
		}
		Step(clocks);
		Synchronize();
	}

	[Inline] public void Step(uint32 clocks)
	{
		if ((mWqCount | mWqRemaining | mMulDivRemaining | mGte.mRemaining) == 0 && (int32)clocks < mCyclesUntilForcedSync)
		{
			mAccruedCycles += clocks;
			mCyclesUntilForcedSync -= (int32)clocks;
			return;
		}
		StepSlow(clocks);
	}

	void StepSlow(uint32 clocksIn)
	{
		uint32 clocks = clocksIn;
		if (clocks == 0) return;

		if (mCyclesUntilForcedSync <= 0) ResetNextEvent();

		while (clocks > 0)
		{
			uint32 stepClocks = clocks;
			stepClocks = Math.Min(stepClocks, (uint32)mCyclesUntilForcedSync);
			if ((mWqCount | mWqRemaining) != 0) stepClocks = WriteQueueWindow(stepClocks);

			mMulDivRemaining -= Math.Min(mMulDivRemaining, stepClocks);
			mGte.mRemaining -= Math.Min(mGte.mRemaining, stepClocks);
			mAccruedCycles += stepClocks;
			clocks -= stepClocks;
			mCyclesUntilForcedSync -= (int32)stepClocks;

			if (mWqRemaining != 0) WriteQueueAdvance(stepClocks);
			if (mWqStalled || mCyclesUntilForcedSync <= 0) Synchronize();
		}
	}

	public void Synchronize()
	{
		if (mAccruedCycles == 0) return;
		ResetNextEvent();
		mSys.mTimer.Step(mAccruedCycles);
		mSys.mDisc.Step(mAccruedCycles);
		mSys.mPeripheral.Step(mAccruedCycles);
		uint32 clocks;
		if ((clocks = mSys.mDisc.NextEvent()) != 0) SetNextEvent(clocks);
		if ((clocks = mSys.mPeripheral.NextEvent()) != 0) SetNextEvent(clocks);
		mThread.Step(mAccruedCycles);
		mAccruedCycles = 0;
		mThread.Synchronize();
	}

	// ---- write queue ----
	uint32 WriteQueueWindow(uint32 clocks)
	{
		mWqStalled = false;

		if (mBusAccess) return clocks;

		if (mSys.mDma.Active)
		{
			mWqPage = 0xffffffff;
			mWqStalled = true;
			return Math.Min(clocks, Math.Min(DmaStallGranularity, mSys.mDma.CpuReleaseWindow()));
		}

		if (mWqRemaining == 0)
		{
			if (mWqCount == 0) return clocks;

			let entry = mWqEntries[mWqHead];
			if (entry.address <= 0x007fffff)
			{
				if (entry.size == (uint32)Sz.Word && entry.lanes == 15)
				{
					uint32 page = (entry.address & mRam.mMaskByte) & ~0x3ffU;
					mWqRemaining = mWqPage == page ? 2U : 4U;
					mWqPage = page;
				}
				else
				{
					mWqRemaining = 4;
					mWqPage = 0xffffffff;
				}
			}
			else
			{
				mWqRemaining = mSys.mBus.CalcAccessTime(true, false, entry.address, entry.size);
				mWqPage = 0xffffffff;
			}

			mWqHead = (mWqHead + 1) & 3;
			mWqCount--;
			CommitWrite(entry.address, entry.data, (int)entry.size, entry.lanes);
		}
		return Math.Min(clocks, mWqRemaining);
	}

	void WriteQueueAdvance(uint32 clocks)
	{
		if (mWqStalled || mBusAccess || mWqRemaining == 0) return;
		mWqRemaining -= clocks;
		if (mWqRemaining != 0) return;
		if (mWqCount == 0) mWqPage = 0xffffffff;
	}

	void FlushWriteQueue()
	{
		while (mWqCount != 0 || mWqRemaining != 0)
		{
			Step(mWqRemaining != 0 ? mWqRemaining : 4);
		}
	}

	public void BeginBusTransaction(uint32 address, uint32 size)
	{
		uint32 physical = address & 0x1fffffff;
		let dma = mSys.mDma;
		if (physical <= 0x007fffff && (mWqCount | mWqRemaining) == 0)
		{
			if (!dma.Active && (dma.mEnabledMask == 0 || mThread.mClock + (uint64)mAccruedCycles * mThread.mScalar < dma.mThread.mClock))
			{
				mBusAccess = true;
				mWqPage = 0xffffffff;
				mBusTransactionClocks = 3 + ((size + 3) / 4);
				return;
			}
		}

		if ((address >> 29) == 5)
		{
			if (mWqCount != 0 || mWqRemaining != 0) FlushWriteQueue();
		}
		if ((physical & 0xfffffc00) == 0x1f800000) return;

		if (mWqCount != 0)
		{
			uint32 WordAddress(uint32 value)
			{
				var v = value;
				if (v <= 0x007fffff) v &= mRam.mMaskByte;
				return v & ~3U;
			}
			uint32 first = WordAddress(physical);
			uint32 last = first + ((size - 1) & ~3U);
			for (uint32 index = 0; index < mWqCount; index++)
			{
				let entry = mWqEntries[(mWqHead + index) & 3];
				uint32 target = WordAddress(entry.address);
				if (target >= first && target <= last) { FlushWriteQueue(); break; }
			}
		}
		if (mWqRemaining != 0) Step(mWqRemaining);

		if (dma.mEnabledMask != 0 && !dma.Active)
		{
			if (mThread.mClock + (uint64)mAccruedCycles * mThread.mScalar >= dma.mThread.mClock)
			{
				for (int i < 7)
				{
					uint32 id = dma.mChannelsByPriority[i];
					if ((dma.mEnabledMask & (1 << (int)id)) == 0) continue;
					if (dma.mChannels[id].Kick()) break;
				}
			}
		}
		mBusAccess = true;
		if (dma.Active) WaitDMA();
		mWqPage = 0xffffffff;
		if (physical <= 0x007fffff)
		{
			mBusTransactionClocks = 3 + ((size + 3) / 4);
		}
		else
		{
			mBusTransactionClocks = mSys.mBus.CalcAccessTime(false, false, physical, size);
		}
	}

	public void EndBusTransaction()
	{
		if (!mBusAccess) return;
		Step(mBusTransactionClocks);
		mBusAccess = false;
	}

	public bool BusOccupied => mBusAccess || mWqRemaining != 0;
	public bool BusAccess => mBusAccess;

	void QueueWrite(uint32 address, uint32 data, int size, uint32 lanes)
	{
		uint32 physical = address & 0x1fffffff;
		bool buffered = (address >> 29) != 5;
		if (!buffered && (mWqCount != 0 || mWqRemaining != 0)) FlushWriteQueue();

		if ((physical & 0xfffffc00) == 0x1f800000)
		{
			Step(1);
			CommitWrite(physical, data, size, lanes);
			return;
		}
		if (!buffered)
		{
			mBusAccess = true;
			if (mSys.mDma.Active) WaitDMA();
			mWqPage = 0xffffffff;

			CommitWrite(physical, data, size, lanes);
			Step(mSys.mBus.CalcAccessTime(true, false, physical, (uint32)size));
			mBusAccess = false;
			return;
		}
		while (mWqCount == 4) Step(1);
		var entry = ref mWqEntries[(mWqHead + mWqCount) & 3];
		entry.address = physical; entry.data = data; entry.size = (uint32)size; entry.lanes = lanes;
		mWqCount++;
	}

	void CommitWrite(uint32 address, uint32 data, int size, uint32 lanes)
	{
		if (address <= 0x007fffff)
		{
			WriteMem(mRam, address, data, size, lanes);
			return;
		}
		if (address >= 0x1fc00000) { WriteMem(mSys.mBios, address, data, size, lanes); return; }

		if (size == Sz.Byte) { mSys.mBus.Write(Sz.Byte, address, data); return; }
		if (size == Sz.Half) { mSys.mBus.Write(Sz.Half, address, data); return; }
		if (lanes == 15) { mSys.mBus.Write(Sz.Word, address, data); return; }
		switch (lanes)
		{
		case 1: mSys.mBus.Write(Sz.Byte, address, data);
		case 3: mSys.mBus.Write(Sz.Half, address, data);
		case 7:
			mSys.mBus.Write(Sz.Half, address, data);
			mSys.mBus.Write(Sz.Byte, address + 2, data >> 16);
		case 8: mSys.mBus.Write(Sz.Byte, address + 3, data >> 24);
		case 12: mSys.mBus.Write(Sz.Half, address + 2, data >> 16);
		case 14:
			mSys.mBus.Write(Sz.Byte, address + 1, data >> 8);
			mSys.mBus.Write(Sz.Half, address + 2, data >> 16);
		default: break;
		}
	}

	static void WriteMem(RamBlock memory, uint32 address, uint32 data, int size, uint32 lanes)
	{
		if (size == Sz.Byte) { memory.WriteByte(address, data); return; }
		if (size == Sz.Half) { memory.WriteHalf(address, data); return; }
		if (lanes == 15) { memory.WriteWord(address, data); return; }
		for (int b < 4)
		{
			if ((lanes & (1U << b)) != 0) memory.WriteByte(address + (uint32)b, data >> (b * 8));
		}
	}

	// ---- delay slots ----
	uint32 LoadPending(int target)
	{
		if (mDelayLoad[0].target == target) return mDelayLoad[0].source;
		return r[target];
	}

	void Load(int target, uint32 source)
	{
		if (mDelayLoad[0].target == target) mDelayLoad[0].target = -1;
		mDelayLoad[1].target = target;
		mDelayLoad[1].source = source;
		mLoadPending = 2;
	}

	void Store(int target, uint32 source)
	{
		if (mDelayLoad[0].target == target) mDelayLoad[0].target = -1;
		r[target] = source;
	}

	void Branch(uint32 address, bool take = true)
	{
		mDelayBranch[1].slot = true;
		mDelayBranch[1].take = take;
		mDelayBranch[1].address = address;
		mBranchPending = 2;
	}

	void BranchCoprocessor(bool condition, int32 imm)
	{
		bool take = (((mInstruction >> 16) & 1) != 0) == condition;
		Branch((uint32)((int32)pd + (imm << 2)), take);
	}

	void ProcessDelayLoad()
	{
		if (mDelayLoad[0].target >= 0) r[mDelayLoad[0].target] = mDelayLoad[0].source;
		mDelayLoad[0] = mDelayLoad[1];
		mDelayLoad[1] = .() { target = -1, source = 0 };
		mLoadPending >>= 1;
	}

	void ProcessDelayBranch()
	{
		if (mDelayBranch[0].take)
		{
			if (mDelayBranch[0].address == pc && pb == pc + 4)
			{
				if (Peek(pb) == 0 && mFrame[0].interruptEnable && InterruptsPendingMask() == 0)
				{
					if (!mBpActive) Idle();
				}
			}
		}
		if (mDelayBranch[1].take)
		{
			pd = mDelayBranch[1].address;
			if (!mFastBooted && pd == 0x80030000)
			{
				mFastBooted = true;
				if (mSys.mDisc.HasDisc && !mSys.mDisc.AudioCD && mSys.mFastBoot) pd = r[31];
			}
		}
		mDelayBranch[0] = mDelayBranch[1];
		mDelayBranch[1] = default;
		mBranchPending >>= 1;
	}

	// ---- memory ----
	uint32 FetchInstr(uint32 address)
	{
		if ((address & 0x7fffffff) <= 0x007fffff)
		{
			return mIcache.Fetch(address);
		}

		uint32 physicalAddress = address & 0x1fffffff;
		if ((physicalAddress & 0xfffffc00) == 0x1f800000
			|| (physicalAddress & 0xfffffff0) == 0x1f801070
			|| (physicalAddress & 0xfffffff0) == 0x1f801820)
		{
			ExcBusInstruction();
			return 0;
		}

		switch (address >> 29)
		{
		// cached
		case 0, 4: return mIcache.Fetch(address);

		// uncached
		case 5:
			{
				if (address <= 0xa07fffff)
				{
					BeginBusTransaction(address, Sz.Word);
					uint32 data = mRam.ReadWord(address);
					EndBusTransaction();
					return data;
				}
				if (address >= 0xbfc00000)
				{
					BeginBusTransaction(address, Sz.Word);
					uint32 data = mSys.mBios.ReadWord(address);
					EndBusTransaction();
					return data;
				}
				if (address >= 0xbf000000)
				{
					// the CPU cannot execute out of the scratchpad or (most) MMIO register areas
					return 0;
				}
				ExcBusInstruction();
				return 0;
			}
		default:
			ExcBusInstruction();
			return 0; // nop
		}
	}

	// peek at the next instruction, does not consume cycles
	uint32 Peek(uint32 addressIn)
	{
		uint32 address = addressIn & 0x1fffffff;
		if (address <= 0x007fffff) return mRam.ReadWord(address);
		if (address >= 0x1fc00000) return mSys.mBios.ReadWord(address);
		return 0;
	}

	uint32 ReadIO(int size, uint32 address)
	{
		BeginBusTransaction(address, (uint32)size);
		if (mSys.mBus.GetBusConfiguration(address).width == 0)
		{
			uint32 data = mSys.mBus.Read(size, address);
			EndBusTransaction();
			return data;
		}
		EndBusTransaction();
		return mSys.mBus.Read(size, address);
	}

	// read data from the bus
	uint32 ReadBus(int size, uint32 address)
	{
		if (!mCacheIsolate && (address & 0x7fffffff) <= 0x007fffff)
		{
			BeginBusTransaction(address, (uint32)size);
			uint32 data = ReadRam(size, address);
			EndBusTransaction();
			return data;
		}

		if (address >= 0xfffe0000) return ReadMemCtl(size, address);

		switch (address >> 29)
		{
		case 0, 4: // KUSEG / KSEG0 (cached)
			{
				if (mCacheIsolate)
				{
					if (mSys.mMemory.cCodeEnable) return mIcache.Read(address);
					if (mSys.mMemory.cScratchpadEnable) return ReadScratch(size, address);
					return 0; // nop
				}
				uint32 low = address & 0x7fffffff;
				if (low <= 0x007fffff)
				{
					BeginBusTransaction(address, (uint32)size);
					uint32 data = ReadRam(size, address);
					EndBusTransaction();
					return data;
				}
				if (low >= 0x1fc00000 && low < 0x20000000)
				{
					BeginBusTransaction(address, (uint32)size);
					uint32 data = ReadBios(size, address);
					EndBusTransaction();
					return data;
				}
				if (low >= 0x1f000000 && low < 0x20000000) return ReadIO(size, address);
				ExcBusData();
				return 0; // nop
			}
		case 5: // KSEG1
			{
				if (address <= 0xa07fffff)
				{
					BeginBusTransaction(address, (uint32)size);
					uint32 data = ReadRam(size, address);
					EndBusTransaction();
					return data;
				}
				if (address >= 0xbfc00000)
				{
					BeginBusTransaction(address, (uint32)size);
					uint32 data = ReadBios(size, address);
					EndBusTransaction();
					return data;
				}
				if (address >= 0xbf000000) return ReadIO(size, address);
				ExcBusData();
				return 0;
			}
		default:
			ExcBusData();
			return 0;
		}
	}

	uint32 ReadRam(int size, uint32 address)
	{
		if (size == Sz.Byte) return mRam.ReadByte(address);
		if (size == Sz.Half) return mRam.ReadHalf(address);
		return mRam.ReadWord(address);
	}

	uint32 ReadBios(int size, uint32 address)
	{
		let b = mSys.mBios;
		if (size == Sz.Byte) return b.ReadByte(address);
		if (size == Sz.Half) return b.ReadHalf(address);
		return b.ReadWord(address);
	}

	uint32 ReadScratch(int size, uint32 address)
	{
		if (size == Sz.Byte) return mScratchpad.ReadByte(address);
		if (size == Sz.Half) return mScratchpad.ReadHalf(address);
		return mScratchpad.ReadWord(address);
	}

	uint32 ReadMemCtl(int size, uint32 address)
	{
		let m = mSys.mMemory;
		if (size == Sz.Byte) return m.ReadByte(address);
		if (size == Sz.Half) return m.ReadHalf(address);
		return m.ReadWord(address);
	}

	uint32 ReadWordPartial(uint32 addressIn, uint32 lanes)
	{
		uint32 address = addressIn;
		if (mBpActive)
		{
			uint32 start = (lanes & 1) != 0 ? address & ~3U : address;
			if (BpTestData(false, 1, start)) return 0;
		}

		address &= ~3U;
		return ReadBusWordPartial(address, lanes);
	}

	void WriteWordPartial(uint32 addressIn, uint32 data, uint32 lanes)
	{
		uint32 address = addressIn;
		if (mBpActive)
		{
			uint32 start = (lanes & 1) != 0 ? address & ~3U : address;
			if (BpTestData(true, 1, start)) return;
		}

		address &= ~3U;
		WriteBus(Sz.Word, address, data, lanes);
	}

	uint32 ReadBusWordPartial(uint32 addressIn, uint32 lanes)
	{
		uint32 address = addressIn;
		let virtualAddress = addressIn;
		if (!mCacheIsolate && (address & 0x7fffffff) <= 0x007fffff)
		{
			BeginBusTransaction(virtualAddress, Sz.Word);
			uint32 data = mRam.ReadWord(address);
			EndBusTransaction();
			return data;
		}

		uint32 Read16BitBus()
		{
			if (lanes == 15) return mSys.mBus.Read(Sz.Word, address);
			mSys.mBus.Read(Sz.Half, address + ((lanes & 3) != 0 ? 0U : 2U));
			return mSys.mBus.mReadLatch;
		}

		if (address >= 0xfffe0000) return mSys.mMemory.ReadWord(address);

		switch (address >> 29)
		{
		case 0, 4, 5:
			{
				if (address >> 29 != 5 && mCacheIsolate)
				{
					if (mSys.mMemory.cCodeEnable) return mIcache.Read(address);
					if (mSys.mMemory.cScratchpadEnable) return mScratchpad.ReadWord(address);
					return 0;
				}
				uint32 low = address & 0x1fffffff;
				uint32 region = address >> 29;
				bool inRam = region == 5 ? address <= 0xa07fffff : (address & 0x7fffffff) <= 0x007fffff;
				if (inRam)
				{
					BeginBusTransaction(virtualAddress, Sz.Word);
					uint32 data = mRam.ReadWord(address);
					EndBusTransaction();
					return data;
				}
				bool inBios = region == 5 ? address >= 0xbfc00000 : (address & 0x1fffffff) >= 0x1fc00000;
				if (inBios)
				{
					BeginBusTransaction(virtualAddress, Sz.Word);
					uint32 data = mSys.mBios.ReadWord(address);
					EndBusTransaction();
					return data;
				}
				bool inIo = region == 5 ? address >= 0xbf000000 : (address & 0x1fffffff) >= 0x1f000000;
				if (inIo)
				{
					address &= 0x1fffffff;
					if (address >= 0x1f801c00 && address <= 0x1f801fff && mSys.mBus.GetBusConfiguration(address).width == (uint32)Sz.Half)
					{
						BeginBusTransaction(virtualAddress, lanes == 15 ? (uint32)Sz.Word : (uint32)Sz.Half);
						EndBusTransaction();
						return Read16BitBus();
					}
					return ReadIO(Sz.Word, virtualAddress);
				}
				ExcBusData();
				return 0;
			}
		default:
			ExcBusData();
			return 0;
		}
	}

	public uint32 Read(int size, uint32 address)
	{
		if (mBpActive && BpTestData(false, size, address)) return 0;

		if ((size == Sz.Half && (address & 1) != 0) || (size == Sz.Word && (address & 3) != 0))
		{
			ExcAddress(false, address);
			return 0;
		}

		return ReadBus(size, address);
	}

	void WriteBus(int size, uint32 address, uint32 data, uint32 lanes)
	{
		if (!mCacheIsolate && (address & 0x7fffffff) <= 0x007fffff)
		{
			QueueWrite(address, data, size, lanes);
			return;
		}

		void WriteScratchpad()
		{
			if (lanes == (1U << size) - 1)
			{
				if (size == Sz.Byte) mScratchpad.WriteByte(address, data);
				else if (size == Sz.Half) mScratchpad.WriteHalf(address, data);
				else mScratchpad.WriteWord(address, data);
				return;
			}
			for (int b < size)
			{
				if ((lanes & (1U << b)) != 0) mScratchpad.WriteByte(address + (uint32)b, data >> (b * 8));
			}
		}

		if (address >= 0xfffe0000)
		{
			let m = mSys.mMemory;
			if (size == Sz.Byte) m.WriteByte(address, data);
			else if (size == Sz.Half) m.WriteHalf(address, data);
			else m.WriteWord(address, data);
			return;
		}

		switch (address >> 29)
		{
		case 0, 4: // KUSEG / KSEG0 (cached)
			{
				if (mCacheIsolate)
				{
					let m = mSys.mMemory;
					if (m.cTagTest && m.cCodeEnable) { mIcache.WriteTag(address, data); return; }
					if ((m.cInvalidate || m.cLock) && m.cCodeEnable) { mIcache.WriteTag(address, 0); return; }
					if (m.cCodeEnable) { mIcache.WriteData(address, data); return; }
					if (m.cScratchpadEnable) { WriteScratchpad(); return; }
					return;
				}
				uint32 low = address & 0x7fffffff;
				if ((low <= 0x007fffff) || (low >= 0x1fc00000 && low < 0x20000000) || (low >= 0x1f000000 && low < 0x20000000))
				{
					QueueWrite(address, data, size, lanes);
					return;
				}
				ExcBusData();
			}
		case 5: // KSEG1
			{
				if (address <= 0xa07fffff || address >= 0xbfc00000 || address >= 0xbf000000)
				{
					QueueWrite(address, data, size, lanes);
					return;
				}
				ExcBusData();
			}
		default:
			ExcBusData();
		}
	}

	public void Write(int size, uint32 address, uint32 data, uint32 lanesIn = 0)
	{
		uint32 lanes = lanesIn != 0 ? lanesIn : (1U << size) - 1;
		if (mBpActive && BpTestData(true, size, address)) return;

		if ((size == Sz.Half && (address & 1) != 0) || (size == Sz.Word && (address & 3) != 0))
		{
			ExcAddress(true, address);
			return;
		}

		WriteBus(size, address, data, lanes);
	}

	// ---- exceptions ----
	void ExcTrigger(uint32 code, bool hardwareBreakpoint = false)
	{
		mExcTriggered = true;

		mFrame[2] = mFrame[1];
		mFrame[1] = mFrame[0];
		mFrame[0] = default;

		mCauseExceptionCode = code;
		mCauseCoprocessorError = 0;

		// CE is not set for Bus Errors or Hardware Breakpoints
		if (code != 6 && code != 7 && !hardwareBreakpoint)
		{
			mCauseCoprocessorError = (mInstruction >> 26) & 3;
		}

		mCauseBranchDelay = mDelayBranch[0].slot;
		mCauseBranchTaken = mDelayBranch[0].take;

		mEpc = pc;
		if (mCauseBranchDelay)
		{
			mEpc -= 4;
			if (mCauseBranchTaken) mTargetAddress = mDelayBranch[0].address;
			else mTargetAddress = pd;
		}

		// hardware bug: if an interrupt is triggered when a GTE instruction is next, the GTE instruction is erroneously executed
		if (mCauseExceptionCode == 0)
		{
			mInstruction = Peek(pc);
			if ((mInstruction >> 25) == 37) DecoderExecute();
		}

		// exceptions and interrupts discard the execution of delay slots
		mDelayBranch[0] = default;
		mDelayBranch[1] = default;
		mBranchPending = 0;
		pc = !mVectorLocation ? 0x80000080 : 0xbfc00180;
		pd = pc;
	}

	void ExcInterrupt() { ExcTrigger(0); }

	void ExcAddress(bool write, uint32 address)
	{
		ExcTrigger(write ? 5U : 4U);
		mBadVirtualAddress = address;
	}

	void ExcBusInstruction() { ExcTrigger(6); }
	void ExcBusData() { ExcTrigger(7); mCauseCoprocessorError = 0; }
	void ExcSystemCall() { ExcTrigger(8); }

	void ExcBreakpoint(bool overrideVectorLocation)
	{
		ExcTrigger(9, overrideVectorLocation);
		if (overrideVectorLocation) { pc -= 0x40; pd -= 0x40; }
	}

	void ExcReservedInstruction() { ExcTrigger(10); }
	void ExcCoprocessor() { ExcTrigger(11); }
	void ExcArithmeticOverflow() { ExcTrigger(12); }

	// ---- breakpoints ----
	bool BpTestCode(uint32 address)
	{
		mBpLastPC = pc;

		if (!mBp.eMaster) return false;
		if (!mBp.eKernel && (address >> 31) == 1) return false;
		if (!mBp.eUser && (address >> 31) == 0) return false;
		if (!mBp.tCode) return false;
		if (((address ^ mBp.addrCode) & mBp.maskCode) != 0) return false;

		bool triggered = false;

		if (mBp.tCode)
		{
			mBp.stAny = true;
			mBp.stCode = true;
			triggered = true;
		}

		if (mBp.tTrace && pc != mBpLastPC + 4)
		{
			mBp.stAny = true;
			mBp.stTrace = true;
			triggered = true;
		}

		if (!triggered) return false;
		if (!mBp.eTrap) return false;

		if ((address & 3) != 0) { ExcAddress(false, address); return true; }
		ExcBreakpoint(true);
		return true;
	}

	bool BpTestData(bool write, int size, uint32 address)
	{
		if (!mBp.eMaster) return false;
		if (!mBp.eKernel && (address >> 31) == 1) return false;
		if (!mBp.eUser && (address >> 31) == 0) return false;
		if (!mBp.tData) return false;
		if (!write && !mBp.tRead) return false;
		if (write && !mBp.tWrite) return false;
		if (((address ^ mBp.addrData) & mBp.maskData) != 0) return false;

		mBp.stAny = true;
		mBp.stData = true;
		if (!write) mBp.stRead = true;
		if (write) mBp.stWrite = true;

		if ((size == Sz.Half && (address & 1) != 0) || (size == Sz.Word && (address & 3) != 0))
		{
			ExcAddress(write, address);
			return true;
		}
		if (!mBp.eTrap) return false;

		ExcBreakpoint(true);
		mCauseCoprocessorError = 0;
		return true;
	}

	// ---- main loop ----
	void InstructionPrologue(uint32 instruction)
	{
		mPipeAddress = pc;
		mInstruction = instruction;
	}

	void InstructionEpilogue()
	{
		pb = pc;
		pc = pd;
		pd = pd + 4;

		if (mLoadPending != 0) ProcessDelayLoad();
		if (mBranchPending != 0) ProcessDelayBranch();
		r[0] = 0;

		if (InterruptsPendingMask() != 0)
		{
			ExcInterrupt();
		}
		if (mExcTriggered) mExcTriggered = false;
	}

	public void Main()
	{
		// we need to return periodically to allow save states/exit/etc to function
		while (true)
		{
			if (mBpActive && BpTestCode(pc))
			{
				InstructionEpilogue();
				return;
			}

			if ((pc & 3) != 0)
			{
				ExcAddress(false, pc);
				InstructionEpilogue();
				return;
			}

			uint32 instruction = FetchInstr(pc);
			if (mExcTriggered)
			{
				InstructionEpilogue();
				return;
			}

			InstructionPrologue(instruction);
			DecoderExecute();
			InstructionEpilogue();

			if (++mInstructionsSinceYield >= 512)
			{
				mInstructionsSinceYield = 0;
				Synchronize();
				break;
			}
		}
	}

	public void Power(bool reset)
	{
		mThread.Create(mSys.Frequency);
		for (uint32 i = 0; i < mRam.mSize; i += 4) mRam.WriteWord(i, mSys.Rnd());
		for (uint32 i = 0; i < mScratchpad.mSize; i += 4) mScratchpad.WriteWord(i, mSys.Rnd());

		mAccruedCycles = 0;
		ResetNextEvent();
		mInstructionsSinceYield = 0;
		mMulDivRemaining = 0;
		mGte.mRemaining = 0;
		mGte.mCommand = 0;
		mWqHead = 0; mWqCount = 0; mWqRemaining = 0; mWqPage = 0xffffffff; mWqStalled = false;
		mBusAccess = false;

		mPipeAddress = 0;
		mInstruction = 0;
		mDelayLoad[0] = .() { target = -1, source = 0 };
		mDelayLoad[1] = .() { target = -1, source = 0 };
		mDelayBranch[0] = default;
		mDelayBranch[1] = default;
		mDelayInterrupt = 0;
		mBranchPending = 0;
		mLoadPending = 0;
		mIcache.Power(reset);
		mFastBooted = false;
		mExcTriggered = false;
		mBpLastPC = 0;
		mBpActive = false;
		for (int i < 32) r[i] = 0;
		lo = 0; hi = 0; pb = 0;
		pc = 0xbfc00000;
		pd = pc + 4;
		mBp = default;
		mTargetAddress = 0;
		mBadVirtualAddress = 0;
		for (int i < 3) mFrame[i] = default;
		mInterruptMask = 0;
		mCacheIsolate = false; mCacheSwap = false; mCacheParityZero = false; mCacheLoadWasData = false; mCacheParityError = false;
		mTlbShutdown = false; mVectorLocation = false; mReverseEndian = false;
		mEnCop0 = true; mEnCop1 = false; mEnCop2 = true; mEnCop3 = false;
		mCauseExceptionCode = 0; mCauseInterruptPending = 0; mCauseCoprocessorError = 0;
		mCauseBranchTaken = false; mCauseBranchDelay = false;
		mEpc = 0;
		mGte.Reset();
	}

	// ---- decoder ----
	void DecoderExecute()
	{
		uint32 op = mInstruction;
		int rs = (int)((op >> 21) & 31);
		int rt = (int)((op >> 16) & 31);
		int rd = (int)((op >> 11) & 31);
		int32 immS = (int32)(int16)op;
		uint32 immU = op & 0xffff;
		switch (op >> 26)
		{
		case 0x00: DecoderSpecial();
		case 0x01: DecoderRegimm();
		case 0x02: Branch((pd & 0xf0000000) + ((op & 0x03ffffff) << 2));
		case 0x03: Branch((pd & 0xf0000000) + ((op & 0x03ffffff) << 2)); Store(31, pd + 4);
		case 0x04: Branch((uint32)((int32)pd + (immS << 2)), r[rs] == r[rt]);
		case 0x05: Branch((uint32)((int32)pd + (immS << 2)), r[rs] != r[rt]);
		case 0x06: Branch((uint32)((int32)pd + (immS << 2)), (int32)r[rs] <= 0);
		case 0x07: Branch((uint32)((int32)pd + (immS << 2)), (int32)r[rs] > 0);
		case 0x08: // ADDI
			{
				uint32 s = r[rs];
				uint32 sum = s + (uint32)immS;
				if ((~(s ^ (uint32)immS) & (s ^ sum) & 0x80000000) != 0) { ExcArithmeticOverflow(); return; }
				Store(rt, sum);
			}
		case 0x09: Store(rt, r[rs] + (uint32)immS);
		case 0x0a: Store(rt, (int32)r[rs] < immS ? 1U : 0U);
		case 0x0b: Store(rt, r[rs] < (uint32)immS ? 1U : 0U);
		case 0x0c: Store(rt, r[rs] & immU);
		case 0x0d: Store(rt, r[rs] | immU);
		case 0x0e: Store(rt, r[rs] ^ immU);
		case 0x0f: Store(rt, immU << 16);
		case 0x10: DecoderScc();
		case 0x11: // COP1
			{
				if (!mEnCop1) { ExcCoprocessor(); return; }
				if (((op >> 21) & 0x1f) == 0x08) BranchCoprocessor(false, immS);
			}
		case 0x12: DecoderGte();
		case 0x13: // COP3
			{
				if (!mEnCop3) { ExcCoprocessor(); return; }
				if (((op >> 21) & 0x1f) == 0x08) BranchCoprocessor(false, immS);
			}
		case 0x20: // LB
			{
				uint32 data = Read(Sz.Byte, r[rs] + (uint32)immS);
				Load(rt, (uint32)(int32)(int8)data);
			}
		case 0x21: // LH
			{
				uint32 data = Read(Sz.Half, r[rs] + (uint32)immS);
				if (mExcTriggered) return;
				Load(rt, (uint32)(int32)(int16)data);
			}
		case 0x22: Lwl(rt, r[rs] + (uint32)immS);
		case 0x23: // LW
			{
				uint32 data = Read(Sz.Word, r[rs] + (uint32)immS);
				if (mExcTriggered) return;
				Load(rt, data);
			}
		case 0x24: // LBU
			{
				uint32 data = Read(Sz.Byte, r[rs] + (uint32)immS);
				Load(rt, data & 0xff);
			}
		case 0x25: // LHU
			{
				uint32 data = Read(Sz.Half, r[rs] + (uint32)immS);
				if (mExcTriggered) return;
				Load(rt, data & 0xffff);
			}
		case 0x26: Lwr(rt, r[rs] + (uint32)immS);
		case 0x28: Write(Sz.Byte, r[rs] + (uint32)immS, r[rt]);
		case 0x29: Write(Sz.Half, r[rs] + (uint32)immS, r[rt]);
		case 0x2a: // SWL
			{
				uint32 address = r[rs] + (uint32)immS;
				uint32 offset = address & 3;
				WriteWordPartial(address, r[rt] >> (int)(24 - offset * 8), (1U << (int)(offset + 1)) - 1);
			}
		case 0x2b: Write(Sz.Word, r[rs] + (uint32)immS, r[rt]);
		case 0x2e: // SWR
			{
				uint32 address = r[rs] + (uint32)immS;
				uint32 offset = address & 3;
				WriteWordPartial(address, r[rt] << (int)(offset * 8), (15U << (int)offset) & 15);
			}
		case 0x30: // LWC0
			{
				uint32 a = r[rs] + (uint32)immS;
				if ((a & 3) != 0) { Read(Sz.Word, a); return; }
				if (!mEnCop0) { ExcCoprocessor(); return; }
				Read(Sz.Word, a); // write target unknown
			}
		case 0x31: // LWC1
			{
				uint32 a = r[rs] + (uint32)immS;
				if ((a & 3) != 0) { Read(Sz.Word, a); return; }
				if (!mEnCop1) { ExcCoprocessor(); return; }
				Read(Sz.Word, a);
			}
		case 0x32: // LWC2
			{
				uint32 a = r[rs] + (uint32)immS;
				if ((a & 3) != 0) { Read(Sz.Word, a); return; }
				if (!mEnCop2) { ExcCoprocessor(); return; }
				uint32 data = Read(Sz.Word, a);
				if (mExcTriggered) return;
				mGte.SetDataRegister((uint32)rt, data);
			}
		case 0x33: // LWC3
			{
				uint32 a = r[rs] + (uint32)immS;
				if ((a & 3) != 0) { Read(Sz.Word, a); return; }
				if (!mEnCop3) { ExcCoprocessor(); return; }
				Read(Sz.Word, a);
			}
		case 0x38: // SWC0
			{
				uint32 a = r[rs] + (uint32)immS;
				if ((a & 3) != 0) { Write(Sz.Word, a, 0); return; }
				if (!mEnCop0) { ExcCoprocessor(); return; }
				Write(Sz.Word, a, Peek(mPipeAddress + 4));
			}
		case 0x39: // SWC1
			{
				uint32 a = r[rs] + (uint32)immS;
				if ((a & 3) != 0) { Write(Sz.Word, a, 0); return; }
				if (!mEnCop1) { ExcCoprocessor(); return; }
				Write(Sz.Word, a, Peek(mPipeAddress + 4));
			}
		case 0x3a: // SWC2
			{
				uint32 a = r[rs] + (uint32)immS;
				if ((a & 3) != 0) { Write(Sz.Word, a, 0); return; }
				if (!mEnCop2) { ExcCoprocessor(); return; }
				mGte.Wait();
				uint32 data = mGte.GetDataRegister((uint32)rt);
				Write(Sz.Word, a, data);
			}
		case 0x3b: // SWC3
			{
				uint32 a = r[rs] + (uint32)immS;
				if ((a & 3) != 0) { Write(Sz.Word, a, 0); return; }
				if (!mEnCop3) { ExcCoprocessor(); return; }
				Write(Sz.Word, a, Peek(mPipeAddress + 4));
			}
		default: ExcReservedInstruction();
		}
	}

	void Lwl(int rt, uint32 address)
	{
		uint32 offset = address & 3;
		uint32[4] lanes = .(1, 3, 7, 15);
		uint32[4] mask = .(0x00ffffff, 0x0000ffff, 0x000000ff, 0x00000000);
		int[4] shift = .(24, 16, 8, 0);

		uint32 mem = ReadWordPartial(address, lanes[offset]);
		if (mExcTriggered) return;
		Load(rt, (LoadPending(rt) & mask[offset]) | (mem << shift[offset]));
	}

	void Lwr(int rt, uint32 address)
	{
		uint32 offset = address & 3;
		uint32[4] lanes = .(15, 14, 12, 8);
		uint32[4] mask = .(0x00000000, 0xff000000, 0xffff0000, 0xffffff00);
		int[4] shift = .(0, 8, 16, 24);

		uint32 mem = ReadWordPartial(address, lanes[offset]);
		if (mExcTriggered) return;
		Load(rt, (LoadPending(rt) & mask[offset]) | (mem >> shift[offset]));
	}

	void DecoderSpecial()
	{
		uint32 op = mInstruction;
		int rs = (int)((op >> 21) & 31);
		int rt = (int)((op >> 16) & 31);
		int rd = (int)((op >> 11) & 31);
		int sa = (int)((op >> 6) & 31);
		switch (op & 0x3f)
		{
		case 0x00: Store(rd, r[rt] << sa);
		case 0x02: Store(rd, r[rt] >> sa);
		case 0x03: Store(rd, (uint32)((int32)r[rt] >> sa));
		case 0x04: Store(rd, r[rt] << (int)(r[rs] & 31));
		case 0x06: Store(rd, r[rt] >> (int)(r[rs] & 31));
		case 0x07: Store(rd, (uint32)((int32)r[rt] >> (int)(r[rs] & 31)));
		case 0x08: Branch(r[rs]); // JR
		case 0x09: { uint32 target = r[rs]; Branch(target); Store(rd, pd + 4); } // JALR
		case 0x0c: ExcSystemCall();
		case 0x0d: ExcBreakpoint(false);
		case 0x10: MulDivStall(); Store(rd, hi);
		case 0x11: hi = r[rs];
		case 0x12: MulDivStall(); Store(rd, lo);
		case 0x13: lo = r[rs];
		case 0x18: // MULT
			{
				int32 s = (int32)r[rs]; int32 t = (int32)r[rt];
				uint32 timing = s < 0 ? ~(uint32)s : (uint32)s;
				mMulDivRemaining = ((timing >> 11) == 0 ? 6U : (timing >> 20) == 0 ? 9U : 13U);
				uint64 result = (uint64)((int64)s * (int64)t);
				lo = (uint32)result;
				hi = (uint32)(result >> 32);
			}
		case 0x19: // MULTU
			{
				uint32 s = r[rs]; uint32 t = r[rt];
				mMulDivRemaining = ((s >> 11) == 0 ? 6U : (s >> 20) == 0 ? 9U : 13U);
				uint64 result = (uint64)s * (uint64)t;
				lo = (uint32)result;
				hi = (uint32)(result >> 32);
			}
		case 0x1a: // DIV
			{
				int32 s = (int32)r[rs]; int32 t = (int32)r[rt];
				mMulDivRemaining = 36;
				if (t != 0)
				{
					lo = (uint32)((int64)s / (int64)t);
					hi = (uint32)((int64)s % (int64)t);
				}
				else
				{
					lo = s < 0 ? 1U : 0xffffffffU;
					hi = (uint32)s;
				}
			}
		case 0x1b: // DIVU
			{
				uint32 s = r[rs]; uint32 t = r[rt];
				mMulDivRemaining = 36;
				if (t != 0)
				{
					lo = s / t;
					hi = s % t;
				}
				else
				{
					lo = 0xffffffff;
					hi = s;
				}
			}
		case 0x20: // ADD
			{
				uint32 s = r[rs]; uint32 t = r[rt];
				uint32 sum = s + t;
				if ((~(s ^ t) & (s ^ sum) & 0x80000000) != 0) { ExcArithmeticOverflow(); return; }
				Store(rd, sum);
			}
		case 0x21: Store(rd, r[rs] + r[rt]);
		case 0x22: // SUB
			{
				uint32 s = r[rs]; uint32 t = r[rt];
				uint32 diff = s - t;
				if (((s ^ t) & (s ^ diff) & 0x80000000) != 0) { ExcArithmeticOverflow(); return; }
				Store(rd, diff);
			}
		case 0x23: Store(rd, (uint32)(r[rs] - r[rt]));
		case 0x24: Store(rd, r[rs] & r[rt]);
		case 0x25: Store(rd, r[rs] | r[rt]);
		case 0x26: Store(rd, r[rs] ^ r[rt]);
		case 0x27: Store(rd, ~(r[rs] | r[rt]));
		case 0x2a: Store(rd, (int32)r[rs] < (int32)r[rt] ? 1U : 0U);
		case 0x2b: Store(rd, r[rs] < r[rt] ? 1U : 0U);
		default: ExcReservedInstruction();
		}
	}

	void MulDivStall() { if (mMulDivRemaining != 0) Step(mMulDivRemaining); }

	void DecoderRegimm()
	{
		uint32 op = mInstruction;
		int rs = (int)((op >> 21) & 31);
		int32 immS = (int32)(int16)op;
		uint32 sel = (op >> 16) & 0x1f;
		int32 s = (int32)r[rs];
		uint32 target = (uint32)((int32)pd + (immS << 2));
		if (sel == 0x10) { Branch(target, s < 0); Store(31, pd + 4); }       // BLTZAL
		else if (sel == 0x11) { Branch(target, s >= 0); Store(31, pd + 4); } // BGEZAL
		else if ((sel & 1) == 0) Branch(target, s < 0);                      // BLTZ
		else Branch(target, s >= 0);                                         // BGEZ
	}

	// ---- SCC (COP0) ----
	void DecoderScc()
	{
		uint32 op = mInstruction;
		int rt = (int)((op >> 16) & 31);
		int rd = (int)((op >> 11) & 31);
		int32 immS = (int32)(int16)op;
		switch ((op >> 21) & 0x1f)
		{
		case 0x00: // MFC0
			if (SccRegisterMissing(rd)) { ExcReservedInstruction(); return; }
			Load(rt, GetControlRegisterScc(rd));
			return;
		case 0x04: // MTC0
			if (SccRegisterMissing(rd)) { ExcReservedInstruction(); return; }
			SetControlRegisterScc(rd, r[rt]);
			return;
		case 0x08:
			BranchCoprocessor(false, immS);
			return;
		default: break;
		}

		if (((op >> 21) & 0x1f) < 0x10) { ExcReservedInstruction(); return; }

		if ((op & 0x3f) == 0x10) // RFE
		{
			mFrame[0] = mFrame[1];
			mFrame[1] = mFrame[2];
			return;
		}
		// other COP0 functions (TLBR/TLBWI/TLBWR/TLBP on this TLB-less R3000A) are ignored, as in ares
	}

	static bool SccRegisterMissing(int index) => index <= 2 || index == 4 || index == 10;

	uint32 GetControlRegisterScc(int index)
	{
		uint32 data = 0;
		switch (index & 15)
		{
		case 3: data = mBp.addrCode;
		case 5: data = mBp.addrData;
		case 6: data = mTargetAddress;
		case 7:
			data |= mBp.stAny ? 1U : 0;
			data |= mBp.stCode ? 1U << 1 : 0;
			data |= mBp.stData ? 1U << 2 : 0;
			data |= mBp.stRead ? 1U << 3 : 0;
			data |= mBp.stWrite ? 1U << 4 : 0;
			data |= mBp.stTrace ? 1U << 5 : 0;
			data |= (mBp.redirection & 3) << 12;
			data |= (mBp.unknown & 3) << 14;
			data |= mBp.eMaster ? 1U << 23 : 0;
			data |= mBp.tCode ? 1U << 24 : 0;
			data |= mBp.tData ? 1U << 25 : 0;
			data |= mBp.tRead ? 1U << 26 : 0;
			data |= mBp.tWrite ? 1U << 27 : 0;
			data |= mBp.tTrace ? 1U << 28 : 0;
			data |= mBp.eKernel ? 1U << 29 : 0;
			data |= mBp.eUser ? 1U << 30 : 0;
			data |= mBp.eTrap ? 1U << 31 : 0;
		case 8: data = mBadVirtualAddress;
		case 9: data = mBp.maskData;
		case 11: data = mBp.maskCode;
		case 12:
			data |= mFrame[0].interruptEnable ? 1U : 0;
			data |= mFrame[0].userMode ? 1U << 1 : 0;
			data |= mFrame[1].interruptEnable ? 1U << 2 : 0;
			data |= mFrame[1].userMode ? 1U << 3 : 0;
			data |= mFrame[2].interruptEnable ? 1U << 4 : 0;
			data |= mFrame[2].userMode ? 1U << 5 : 0;
			data |= (mInterruptMask & 0xff) << 8;
			data |= mCacheIsolate ? 1U << 16 : 0;
			data |= mCacheSwap ? 1U << 17 : 0;
			data |= mCacheParityZero ? 1U << 18 : 0;
			data |= mCacheLoadWasData ? 1U << 19 : 0;
			data |= mCacheParityError ? 1U << 20 : 0;
			data |= mTlbShutdown ? 1U << 21 : 0;
			data |= mVectorLocation ? 1U << 22 : 0;
			data |= mReverseEndian ? 1U << 25 : 0;
			data |= mEnCop0 ? 1U << 28 : 0;
			data |= mEnCop1 ? 1U << 29 : 0;
			data |= mEnCop2 ? 1U << 30 : 0;
			data |= mEnCop3 ? 1U << 31 : 0;
		case 13:
			data |= (mCauseExceptionCode & 31) << 2;
			data |= (mCauseInterruptPending & 0xff) << 8;
			data |= (mCauseCoprocessorError & 3) << 28;
			data |= mCauseBranchTaken ? 1U << 30 : 0;
			data |= mCauseBranchDelay ? 1U << 31 : 0;
		case 14: data = mEpc;
		case 15: data = 0x02; // revision 2, implementation 0
		default: break;
		}
		return data;
	}

	void SetControlRegisterScc(int index, uint32 data)
	{
		switch (index & 15)
		{
		case 3: mBp.addrCode = data;
		case 5: mBp.addrData = data;
		case 6: break; // read-only
		case 7:
			if (!mBpActive && ((data >> 23) & 1) != 0) mBpLastPC = mPipeAddress;
			mBp.stAny = (data & 1) != 0;
			mBp.stCode = (data & (1U << 1)) != 0;
			mBp.stData = (data & (1U << 2)) != 0;
			mBp.stRead = (data & (1U << 3)) != 0;
			mBp.stWrite = (data & (1U << 4)) != 0;
			mBp.stTrace = (data & (1U << 5)) != 0;
			mBp.redirection = (data >> 12) & 3;
			mBp.unknown = (data >> 14) & 3;
			mBp.eMaster = (data & (1U << 23)) != 0;
			mBp.tCode = (data & (1U << 24)) != 0;
			mBp.tData = (data & (1U << 25)) != 0;
			mBp.tRead = (data & (1U << 26)) != 0;
			mBp.tWrite = (data & (1U << 27)) != 0;
			mBp.tTrace = (data & (1U << 28)) != 0;
			mBp.eKernel = (data & (1U << 29)) != 0;
			mBp.eUser = (data & (1U << 30)) != 0;
			mBp.eTrap = (data & (1U << 31)) != 0;
			mBpActive = mBp.eMaster;
		case 8: break; // read-only
		case 9: mBp.maskData = data;
		case 11: mBp.maskCode = data;
		case 12:
			{
				bool interruptsWerePending = InterruptsPendingMask() != 0;
				mFrame[0].interruptEnable = (data & 1) != 0;
				mFrame[0].userMode = (data & 2) != 0;
				mFrame[1].interruptEnable = (data & 4) != 0;
				mFrame[1].userMode = (data & 8) != 0;
				mFrame[2].interruptEnable = (data & 16) != 0;
				mFrame[2].userMode = (data & 32) != 0;
				mInterruptMask = (data >> 8) & 0xff;
				mCacheIsolate = (data & (1U << 16)) != 0;
				mCacheSwap = (data & (1U << 17)) != 0;
				mCacheParityZero = (data & (1U << 18)) != 0;
				mCacheLoadWasData = (data & (1U << 19)) != 0;
				mCacheParityError = (data & (1U << 20)) != 0;
				mVectorLocation = (data & (1U << 22)) != 0;
				mReverseEndian = (data & (1U << 25)) != 0;
				mEnCop0 = (data & (1U << 28)) != 0;
				mEnCop1 = (data & (1U << 29)) != 0;
				mEnCop2 = (data & (1U << 30)) != 0;
				mEnCop3 = (data & (1U << 31)) != 0;
				if (!interruptsWerePending && InterruptsPendingMask() != 0) mDelayInterrupt = 2;
			}
		case 13:
			{
				bool interruptsWerePending = InterruptsPendingMask() != 0;
				mCauseInterruptPending = (mCauseInterruptPending & ~3U) | ((data >> 8) & 3);
				if (!interruptsWerePending && InterruptsPendingMask() != 0) mDelayInterrupt = 1;
			}
		case 14: mEpc = data;
		default: break;
		}
	}

	// ---- GTE (COP2) decoder ----
	void DecoderGte()
	{
		uint32 op = mInstruction;
		int rt = (int)((op >> 16) & 31);
		int rd = (int)((op >> 11) & 31);
		int32 immS = (int32)(int16)op;
		if (((op >> 25) & 1) != 0) mGte.Wait();

		switch ((op >> 21) & 0x1f)
		{
		case 0x00: // MFC2
			if (!mEnCop2) { ExcCoprocessor(); return; }
			mGte.Wait(rd == 28 || rd == 29);
			Load(rt, mGte.GetDataRegister((uint32)rd));
			return;
		case 0x02: // CFC2
			if (!mEnCop2) { ExcCoprocessor(); return; }
			mGte.Wait(rd == 31 && (mGte.mCommand == 0x0a || mGte.mCommand == 0x0e) && mGte.mRemaining == 18);
			Load(rt, mGte.GetControlRegister((uint32)rd));
			return;
		case 0x04: // MTC2
			if (!mEnCop2) { ExcCoprocessor(); return; }
			mGte.SetDataRegister((uint32)rd, r[rt]);
			return;
		case 0x06: // CTC2
			if (!mEnCop2) { ExcCoprocessor(); return; }
			mGte.SetControlRegister((uint32)rd, r[rt]);
			return;
		case 0x08:
			BranchCoprocessor(false, immS);
			return;
		default: break;
		}

		if (((op >> 25) & 1) == 0)
		{
			ExcReservedInstruction();
			return;
		}

		mGte.mCommand = (uint8)(op & 0x3f);
		mGte.mRemaining = mGte.Latency(op);

		bool lm = ((op >> 10) & 1) != 0;
		uint32 tv = (op >> 13) & 3;
		uint32 mv = (op >> 15) & 3;
		uint32 mm = (op >> 17) & 3;
		int sf = ((op >> 19) & 1) != 0 ? 12 : 0;
		switch (op & 0x3f)
		{
		case 0x00, 0x01: mGte.RTPS(lm, sf);
		case 0x06: mGte.NCLIP();
		case 0x0c: mGte.OP(lm, sf);
		case 0x10: mGte.DPCS(lm, sf);
		case 0x11: mGte.INTPL(lm, sf);
		case 0x12: mGte.MVMVA(lm, tv, mv, mm, sf);
		case 0x13: mGte.NCDS(lm, sf);
		case 0x14: mGte.CDP(lm, sf);
		case 0x16: mGte.NCDT(lm, sf);
		case 0x1a, 0x29: mGte.DCPL(lm, sf);
		case 0x1b: mGte.NCCS(lm, sf);
		case 0x1c: mGte.CC(lm, sf);
		case 0x1e: mGte.NCS(lm, sf);
		case 0x20: mGte.NCT(lm, sf);
		case 0x28: mGte.SQR(lm, sf);
		case 0x2a: mGte.DPCT(lm, sf);
		case 0x2d: mGte.AVSZ3();
		case 0x2e: mGte.AVSZ4();
		case 0x30: mGte.RTPT(lm, sf);
		case 0x3d: mGte.GPF(lm, sf);
		case 0x3e: mGte.GPL(lm, sf);
		case 0x3f: mGte.NCCT(lm, sf);
		default: break;
		}
	}
}
