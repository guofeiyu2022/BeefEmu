// Ported from ares (ISC license), ares/n64/cpu/interpreter-scc.cpp (System Control Coprocessor = COP0)
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
using System;

namespace BeefEmu.N64;

extension Cpu
{
	[Inline] static uint64 Bit(bool b, int pos) => b ? (1UL << pos) : 0UL;

	// ares CPU::getControlRegister
	public uint64 GetControlRegister(int index)
	{
		uint64 data = 0;
		switch (index & 31)
		{
		case 0: // index
			data = scc.index.tlbEntry & 0x3fUL;
			data |= Bit(scc.index.probeFailure, 31);
		case 1: // random
			data = GetControlRandom() & 0x3fUL;
		case 2: // entrylo0
			data = Bit(scc.tlb.global[0], 0) | Bit(scc.tlb.valid[0], 1) | Bit(scc.tlb.dirty[0], 2);
			data |= (uint64)(scc.tlb.cacheAlgorithm[0] & 7) << 3;
			data |= ((scc.tlb.physicalAddress[0] >> 12) & 0xff'ffffUL) << 6;
		case 3: // entrylo1
			data = Bit(scc.tlb.global[1], 0) | Bit(scc.tlb.valid[1], 1) | Bit(scc.tlb.dirty[1], 2);
			data |= (uint64)(scc.tlb.cacheAlgorithm[1] & 7) << 3;
			data |= ((scc.tlb.physicalAddress[1] >> 12) & 0xff'ffffUL) << 6;
		case 4: // context
			data = (uint64)(scc.context.badVirtualAddress & 0x7ffff) << 4;
			data |= scc.context.pageTableEntryBase << 23;
		case 5: // pagemask
			data = (uint64)scc.tlb.pageMask & (0xfffUL << 13);
		case 6: // wired
			data = scc.wired.index & 0x3fUL;
		case 8: // badvaddr
			data = scc.badVirtualAddress;
		case 9: // count
			data = (EffectiveCount >> 1) & 0xffff'ffffUL;
		case 10: // entryhi
			data = scc.tlb.addressSpaceID;
			data |= scc.tlb.virtualAddress & (0x7ff'ffffUL << 13);
			data |= (uint64)(scc.tlb.region & 3) << 62;
		case 11: // compare
			data = (scc.compare >> 1) & 0xffff'ffffUL;
		case 12: // status
			data = Bit(scc.status.interruptEnable, 0)
				| Bit(scc.status.exceptionLevel, 1)
				| Bit(scc.status.errorLevel, 2)
				| ((uint64)(scc.status.privilegeMode & 3) << 3)
				| Bit(scc.status.userExtendedAddressing, 5)
				| Bit(scc.status.supervisorExtendedAddressing, 6)
				| Bit(scc.status.kernelExtendedAddressing, 7)
				| ((uint64)scc.status.interruptMask << 8)
				| Bit(scc.status.de, 16)
				| Bit(scc.status.ce, 17)
				| Bit(scc.status.condition, 18)
				| Bit(scc.status.softReset, 20)
				| Bit(scc.status.tlbShutdown, 21)
				| Bit(scc.status.vectorLocation, 22)
				| Bit(scc.status.instructionTracing, 24)
				| Bit(scc.status.reverseEndian, 25)
				| Bit(scc.status.floatingPointMode, 26)
				| Bit(scc.status.lowPowerMode, 27)
				| Bit(scc.status.enable.coprocessor0, 28)
				| Bit(scc.status.enable.coprocessor1, 29)
				| Bit(scc.status.enable.coprocessor2, 30)
				| Bit(scc.status.enable.coprocessor3, 31);
			SetContextMode(); // (sic) ares does this on every Status read
		case 13: // cause
			data = ((uint64)(scc.cause.exceptionCode & 31) << 2)
				| ((uint64)scc.cause.interruptPending << 8)
				| ((uint64)(scc.cause.coprocessorError & 3) << 28)
				| Bit(scc.cause.branchDelay, 31);
		case 14: // exception program counter
			data = scc.epc;
		case 15: // coprocessor revision identifier
			data = CpuScc.CoprocessorRevision | ((uint64)CpuScc.CoprocessorImplementation << 8);
		case 16: // configuration
			data = (uint64)(scc.configuration.coherencyAlgorithmKSEG0 & 3)
				| ((uint64)(scc.configuration.cu & 3) << 2)
				| (0b11001000110UL << 4)
				| Bit(scc.configuration.bigEndian, 15)
				| (0b00000110UL << 16)
				| ((uint64)(scc.configuration.sysadWritebackPattern & 15) << 24)
				| ((uint64)(scc.configuration.systemClockRatio & 7) << 28);
		case 17: // load linked address
			data = scc.ll;
		case 18: // watchlo
			data = Bit(scc.watchLo.trapOnWrite, 0) | Bit(scc.watchLo.trapOnRead, 1) | (uint64)(scc.watchLo.physicalAddress & 0xffff'fff8U);
		case 19: // watchhi
			data = scc.watchHiPhysicalAddressExtended & 15UL;
		case 20: // xcontext
			data = (uint64)(scc.xcontext.badVirtualAddress & 0x07ff'ffff) << 4;
			data |= (uint64)(scc.xcontext.region & 3) << 31;
			data |= (uint64)(scc.xcontext.pageTableEntryBase & 0x7fff'ffff) << 33;
		case 26: // parity error
			data = scc.parityErrorDiagnostic;
		case 27: // cache error (unused)
			data = scc.cacheErrorUnused;
		case 28: // taglo
			data = scc.tagLo;
		case 29: // taghi
			data = 0;
		case 30: // error exception program counter
			data = scc.epcError;
		default:
			data = scc.latch;
		}
		return data;
	}

	// ares CPU::setControlRegister
	public void SetControlRegister(int index, uint64 data)
	{
		scc.latch = data;
		switch (index & 31)
		{
		case 0: // index
			scc.index.tlbEntry = (uint8)(data & 0x3f);
			scc.index.probeFailure = ((data >> 31) & 1) != 0;
		case 1: // random (read-only)
			break;
		case 2: // entrylo0
			scc.tlb.global[0] = (data & 1) != 0;
			scc.tlb.valid[0] = (data & 2) != 0;
			scc.tlb.dirty[0] = (data & 4) != 0;
			scc.tlb.cacheAlgorithm[0] = (uint8)((data >> 3) & 7);
			scc.tlb.physicalAddress[0] = (scc.tlb.physicalAddress[0] & ~(0xff'ffffUL << 12)) | (((data >> 6) & 0xff'ffffUL) << 12);
		case 3: // entrylo1
			scc.tlb.global[1] = (data & 1) != 0;
			scc.tlb.valid[1] = (data & 2) != 0;
			scc.tlb.dirty[1] = (data & 4) != 0;
			scc.tlb.cacheAlgorithm[1] = (uint8)((data >> 3) & 7);
			scc.tlb.physicalAddress[1] = (scc.tlb.physicalAddress[1] & ~(0xff'ffffUL << 12)) | (((data >> 6) & 0xff'ffffUL) << 12);
		case 4: // context
			scc.context.pageTableEntryBase = (data >> 23) & 0x1ff'ffff'ffffUL; // n41
		case 5: // pagemask
			scc.tlb.pageMask = (scc.tlb.pageMask & ~(0xfffU << 13)) | ((uint32)data & (0xfffU << 13));
		case 6: // wired
			scc.wired.index = (uint8)(data & 0x3f);
		case 8: // badvaddr (read-only)
			break;
		case 9: // count
			FlushCount();
			scc.count = (data & 0xffff'ffffUL) << 1;
		case 10: // entryhi
			scc.tlb.addressSpaceID = (uint8)(data & 0xff);
			scc.tlb.virtualAddress = (scc.tlb.virtualAddress & ~(0x7ff'ffffUL << 13)) | (data & (0x7ff'ffffUL << 13));
			scc.tlb.region = (uint8)((data >> 62) & 3);
		case 11: // compare
			FlushCount();
			scc.compare = (data & 0xffff'ffffUL) << 1;
			SetInterruptPending(CpuInterrupt.Timer, false);
		case 12: // status
		{
			bool floatingPointMode = scc.status.floatingPointMode;
			scc.status.interruptEnable = (data & (1UL << 0)) != 0;
			scc.status.exceptionLevel = (data & (1UL << 1)) != 0;
			scc.status.errorLevel = (data & (1UL << 2)) != 0;
			scc.status.privilegeMode = (uint8)((data >> 3) & 3);
			scc.status.userExtendedAddressing = (data & (1UL << 5)) != 0;
			scc.status.supervisorExtendedAddressing = (data & (1UL << 6)) != 0;
			scc.status.kernelExtendedAddressing = (data & (1UL << 7)) != 0;
			scc.status.interruptMask = (uint8)((data >> 8) & 0xff);
			scc.status.de = (data & (1UL << 16)) != 0;
			scc.status.ce = (data & (1UL << 17)) != 0;
			scc.status.condition = (data & (1UL << 18)) != 0;
			scc.status.softReset = (data & (1UL << 20)) != 0;
			// scc.status.tlbShutdown is read-only
			scc.status.vectorLocation = (data & (1UL << 22)) != 0;
			scc.status.instructionTracing = (data & (1UL << 24)) != 0;
			scc.status.reverseEndian = (data & (1UL << 25)) != 0;
			scc.status.floatingPointMode = (data & (1UL << 26)) != 0;
			scc.status.lowPowerMode = (data & (1UL << 27)) != 0;
			scc.status.enable.coprocessor0 = (data & (1UL << 28)) != 0;
			scc.status.enable.coprocessor1 = (data & (1UL << 29)) != 0;
			scc.status.enable.coprocessor2 = (data & (1UL << 30)) != 0;
			scc.status.enable.coprocessor3 = (data & (1UL << 31)) != 0;
			if (floatingPointMode != scc.status.floatingPointMode)
			{
				// ares CPU::FPU::setFloatingPointMode: nothing to do (the register file layout is handled by fgr_*)
			}
			SetContextMode();
			InterruptPoll();
		}
		case 13: // cause
			scc.cause.interruptPending = (scc.cause.interruptPending & ~3) | (uint8)((data >> 8) & 3);
			InterruptPoll();
		case 14: // exception program counter
			scc.epc = data;
		case 15: // coprocessor revision identifier (read-only)
			break;
		case 16: // configuration
			scc.configuration.coherencyAlgorithmKSEG0 = (uint8)(data & 3);
			scc.configuration.cu = (uint8)((data >> 2) & 3);
			scc.configuration.bigEndian = ((data >> 15) & 1) != 0;
			scc.configuration.sysadWritebackPattern = (uint8)((data >> 24) & 15);
			// scc.configuration.systemClockRatio is read-only
			SetContextMode();
		case 17: // load linked address
			scc.ll = (uint32)data;
		case 18: // watchlo
			scc.watchLo.trapOnWrite = (data & 1) != 0;
			scc.watchLo.trapOnRead = (data & 2) != 0;
			scc.watchLo.physicalAddress = (scc.watchLo.physicalAddress & ~0xffff'fff8U) | ((uint32)data & 0xffff'fff8U);
		case 19: // watchhi
			scc.watchHiPhysicalAddressExtended = (uint8)(data & 15);
		case 20: // xcontext
			scc.xcontext.pageTableEntryBase = (uint32)((data >> 33) & 0x7fff'ffff);
		case 26: // parity error
			scc.parityErrorDiagnostic = (uint8)(data & 0xff);
		case 27: // cache error (unused)
			scc.cacheErrorUnused = 0;
		case 28: // taglo
			scc.tagLo = (uint32)data;
		case 29: // taghi
			break;
		case 30: // error exception program counter
			scc.epcError = data;
		}
	}

	uint32 Rand()
	{
		uint32 x = mRandom;
		x ^= x << 13;
		x ^= x >> 17;
		x ^= x << 5;
		mRandom = x;
		return x;
	}

	// ares CPU::getControlRandom
	uint8 GetControlRandom()
	{
		if (scc.wired.index > 31) return (uint8)(Rand() & 0x3f);
		return (uint8)(Rand() % (uint32)(32 - scc.wired.index) + scc.wired.index);
	}

	void DMFC0(int rt, int rd)
	{
		if (!KernelMode)
		{
			if (!scc.status.enable.coprocessor0) { ExcCoprocessor0(); return; }
			if (context.bits == 32) { ExcReservedInstruction(); return; }
		}
		if (rd == 9) FlushCount();
		ipu.r[rt] = GetControlRegister(rd);
	}

	void DMTC0(int rt, int rd)
	{
		if (!KernelMode)
		{
			if (!scc.status.enable.coprocessor0) { ExcCoprocessor0(); return; }
			if (context.bits == 32) { ExcReservedInstruction(); return; }
		}
		SetControlRegister(rd, ipu.r[rt]);
	}

	void ERET()
	{
		if (!KernelMode)
		{
			if (!scc.status.enable.coprocessor0) { ExcCoprocessor0(); return; }
		}
		if (scc.status.errorLevel)
		{
			SetPc(scc.epcError);
			scc.status.errorLevel = false;
		}
		else
		{
			SetPc(scc.epc);
			scc.status.exceptionLevel = false;
		}
		PipeException();
		scc.llbit = false;
		SetContextMode();
		InterruptPoll();
	}

	void MFC0(int rt, int rd)
	{
		if (!KernelMode)
		{
			if (!scc.status.enable.coprocessor0) { ExcCoprocessor0(); return; }
		}
		if (rd == 9) FlushCount();
		ipu.r[rt] = SExt32((uint32)GetControlRegister(rd));
	}

	void MTC0(int rt, int rd)
	{
		if (!KernelMode)
		{
			if (!scc.status.enable.coprocessor0) { ExcCoprocessor0(); return; }
		}
		SetControlRegister(rd, ipu.r[rt]);
	}

	void TLBP()
	{
		if (!KernelMode)
		{
			if (!scc.status.enable.coprocessor0) { ExcCoprocessor0(); return; }
		}
		scc.index.tlbEntry = 0; // technically undefined
		scc.index.probeFailure = true;
		for (int index = 0; index < CpuTlb.Entries; index++)
		{
			ref TlbEntry entry = ref tlb.entry[index];
			uint32 mask = ~entry.pageMask & ~0x1fffU; // (32-bit mask, like ares)
			if ((entry.virtualAddress & mask) != (scc.tlb.virtualAddress & mask)) continue;
			if (entry.region != scc.tlb.region) continue;
			if (!entry.global[0] || !entry.global[1])
			{
				if (entry.addressSpaceID != scc.tlb.addressSpaceID) continue;
			}
			scc.index.tlbEntry = (uint8)index;
			scc.index.probeFailure = false;
			break;
		}
	}

	void TLBR()
	{
		if (!KernelMode)
		{
			if (!scc.status.enable.coprocessor0) { ExcCoprocessor0(); return; }
		}
		if (scc.index.tlbEntry >= CpuTlb.Entries) return;
		scc.tlb = tlb.entry[scc.index.tlbEntry];
	}

	void TLBWI()
	{
		if (!KernelMode)
		{
			if (!scc.status.enable.coprocessor0) { ExcCoprocessor0(); return; }
		}
		if (scc.index.tlbEntry >= CpuTlb.Entries) return;
		tlb.entry[scc.index.tlbEntry] = scc.tlb;
		tlb.entry[scc.index.tlbEntry].Synchronize();
	}

	void TLBWR()
	{
		if (!KernelMode)
		{
			if (!scc.status.enable.coprocessor0) { ExcCoprocessor0(); return; }
		}
		int index = GetControlRandom();
		if (index >= CpuTlb.Entries) return;
		tlb.entry[index] = scc.tlb;
		tlb.entry[index].Synchronize();
	}
}
