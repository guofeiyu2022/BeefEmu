// Ported from ares (ISC license), ares/n64/cpu/cpu.hpp (data structures of the NEC VR4300)
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
//
// ares uses nall's n1..n64 bit-width integers for COP0/FPU state; here every field is a plain integer or bool and the
// narrowing (masking) that nall does on assignment is done explicitly where the register is written
// (see CpuScc.bf: SetControlRegister).
namespace BeefEmu.N64;

// ares CPU::PhysAccess
public struct PhysAccess
{
	public bool found;   // this is a valid physical access
	public bool cache;   // access must go through cache
	public uint32 paddr; // physical address on 32-bit MIPS bus
	public uint64 vaddr; // virtual address used on the CPU (64-bit)

	public this(bool found, bool cache, uint32 paddr, uint64 vaddr)
	{
		this.found = found;
		this.cache = cache;
		this.paddr = paddr;
		this.vaddr = vaddr;
	}
}

// ares CPU::Context::Segment
static class CpuSegment
{
	public const int Unused = 0;
	public const int Mapped = 1;
	public const int Cached = 2;
	public const int Direct = 3;
	public const int Cached32 = 4;
	public const int Direct32 = 5;
	public const int Kernel64 = 6;
	public const int Supervisor64 = 7;
	public const int User64 = 8;
}

// ares CPU::Interrupt (bit numbers in Cause.interruptPending / Status.interruptMask)
static class CpuInterrupt
{
	public const int Software0 = 0;
	public const int Software1 = 1;
	public const int RCP = 2;
	public const int Cartridge = 3;
	public const int Reset = 4;
	public const int ReadRDB = 5;
	public const int WriteRDB = 6;
	public const int Timer = 7;
}

// ares CPU::Context
public struct CpuContext
{
	public bool bigEndian;     // ares: endian (Little = false, Big = true)
	public uint64 physMask;
	public uint32 mode;        // 0 Kernel, 1 Supervisor, 2 User
	public uint32 bits;        // 32 or 64
	public int[8] segment;     // 512 MiB chunks (CpuSegment)
}

// ares CPU::IPU
public struct CpuIpu
{
	public uint64[32] r;
	public uint64 lo;
	public uint64 hi;
	public uint64 pc; // program counter
}

// ares CPU::TLB::Entry
public struct TlbEntry
{
	public bool[2] global;
	public bool[2] valid;
	public bool[2] dirty;
	public uint8[2] cacheAlgorithm;
	public uint64[2] physicalAddress; // n36
	public uint32 pageMask;
	public uint64 virtualAddress;     // n40
	public uint8 addressSpaceID;
	public uint8 region;              // n2
	// internal:
	public bool globals;
	public uint64 addressMaskHi;      // n40
	public uint64 addressMaskLo;      // n40
	public uint64 addressSelect;      // n40

	// ares TLB::Entry::synchronize
	public void Synchronize() mut
	{
		pageMask = pageMask & (0xAAAU << 13);
		pageMask |= pageMask >> 1;
		globals = global[0] && global[1];
		addressMaskHi = ~(uint64)(pageMask | 0x1fffU) & 0xff'ffff'ffffUL;
		addressMaskLo = (uint64)((pageMask | 0x1fffU) >> 1);
		addressSelect = addressMaskLo + 1;
		physicalAddress[0] &= 0xffff'ffffUL;
		physicalAddress[1] &= 0xffff'ffffUL;
		virtualAddress &= addressMaskHi;
		global[0] = globals;
		global[1] = globals;
	}
}

// ares CPU::TLB (entry array + the 4-entry lookup cache, which is kept as indices into entry; -1 = null)
public struct CpuTlb
{
	public const int Entries = 32;
	public TlbEntry[32] entry;
	public int[4] cacheIndex;
	public int[4] cacheFrequency;
	public uint32 physicalAddress;
}

public struct SccIndex { public uint8 tlbEntry; public bool probeFailure; }
public struct SccContext { public uint32 badVirtualAddress; public uint64 pageTableEntryBase; } // n19, n41
public struct SccWired { public uint8 index; }
public struct SccEnable { public bool coprocessor0; public bool coprocessor1; public bool coprocessor2; public bool coprocessor3; }

public struct SccStatus
{
	public bool interruptEnable;
	public bool exceptionLevel;
	public bool errorLevel;
	public uint8 privilegeMode;
	public bool userExtendedAddressing;
	public bool supervisorExtendedAddressing;
	public bool kernelExtendedAddressing;
	public uint8 interruptMask;
	public bool de;
	public bool ce;
	public bool condition;
	public bool softReset;
	public bool tlbShutdown;
	public bool vectorLocation;
	public bool instructionTracing;
	public bool reverseEndian;
	public bool floatingPointMode;
	public bool lowPowerMode;
	public SccEnable enable;
}

public struct SccCause
{
	public uint8 exceptionCode;
	public uint8 interruptPending;
	public uint8 coprocessorError;
	public bool branchDelay;
}

public struct SccConfiguration
{
	public uint8 coherencyAlgorithmKSEG0;
	public uint8 cu;
	public bool bigEndian;
	public uint8 sysadWritebackPattern;
	public uint8 systemClockRatio;
}

public struct SccWatchLo { public bool trapOnWrite; public bool trapOnRead; public uint32 physicalAddress; }
public struct SccXContext { public uint32 badVirtualAddress; public uint8 region; public uint32 pageTableEntryBase; } // n27, n2, n31

// ares CPU::SCC (coprocessor 0)
public struct CpuScc
{
	public SccIndex index;           // 0
	public TlbEntry tlb;             // 1 Random, 2 EntryLo0, 3 EntryLo1, 5 PageMask, 10 EntryHi
	public SccContext context;       // 4
	public SccWired wired;           // 6
	public uint64 badVirtualAddress; // 8
	public uint64 count;             // 9: n33, 32-bit; +1 to count half-cycles
	public uint64 compare;           // 11: n33
	public SccStatus status;         // 12
	public SccCause cause;           // 13
	public uint64 epc;               // 14
	public const uint8 CoprocessorRevision = 0x22;
	public const uint8 CoprocessorImplementation = 0x0b;
	public SccConfiguration configuration; // 16
	public uint32 ll;                // 17
	public bool llbit;
	public SccWatchLo watchLo;       // 18
	public uint8 watchHiPhysicalAddressExtended; // 19: n4, unused
	public SccXContext xcontext;     // 20
	public uint8 parityErrorDiagnostic; // 26: unused
	public uint32 cacheErrorUnused;  // 27: unused
	public uint32 tagLo;             // 28
	public uint64 epcError;          // 30
	public uint64 latch;
	public bool nmiPending;
	public bool sysadFrozen;

	// ares: `scc = {}` with the member default initializers
	public void Reset() mut
	{
		this = default;
		status.errorLevel = true;
		status.interruptMask = 0xff;
		status.softReset = true;
		status.vectorLocation = true;
		status.floatingPointMode = true;
		status.enable.coprocessor0 = true;
		status.enable.coprocessor1 = true;
		configuration.bigEndian = true;
		configuration.systemClockRatio = 7;
	}
}

// ares CPU::FPU::ControlStatus (flag/enable/cause use the x86 bit layout of ExceptionBits)
public struct CpuFpuCsr
{
	public const uint8 InvalidOperationBit = 0;
	public const uint8 DenormalBit = 1;
	public const uint8 DivisionByZeroBit = 2;
	public const uint8 OverflowBit = 3;
	public const uint8 UnderflowBit = 4;
	public const uint8 InexactBit = 5;
	public const uint8 UnimplementedOperationBit = 6;

	public uint8 roundMode;  // n2
	public uint8 flag;
	public uint8 enable;
	public uint8 cause;
	public bool compare;
	public bool flushSubnormals;
}

// ares CPU::FPU
public struct CpuFpu
{
	public uint64[32] r;
	public const uint8 CoprocessorRevision = 0x00;
	public const uint8 CoprocessorImplementation = 0x0a;
	public CpuFpuCsr csr;
}
