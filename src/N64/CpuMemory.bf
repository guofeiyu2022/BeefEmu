// Ported from ares (ISC license), ares/n64/cpu/{memory.cpp,dcache.cpp,tlb.cpp} and the instruction cache of cpu.hpp
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
using System;

namespace BeefEmu.N64;

extension Cpu
{
	// instruction cache: 512 lines x 8 words (16 KB)
	uint32[512] mIcTag;      // valid bit (bit 0) + tag
	uint32[4096] mIcWords;

	// data cache: 512 lines x 4 words (8 KB)
	uint32[512] mDcTag;      // valid bit (bit 0) + tag
	uint16[512] mDcDirty;
	uint32[2048] mDcWords;

	// ---------------------------------------------------------------------------------------------------------------
	// segments (memory.cpp)

	static int KernelSegment32(uint32 vaddr)
	{
		if (vaddr <= 0x7fff'ffff) return CpuSegment.Mapped; // kuseg
		if (vaddr <= 0x9fff'ffff) return CpuSegment.Cached; // kseg0
		if (vaddr <= 0xbfff'ffff) return CpuSegment.Direct; // kseg1
		return CpuSegment.Mapped;                           // ksseg, kseg3
	}

	static int KernelSegment64(uint64 vaddr)
	{
		if (vaddr <= 0x0000'00ff'ffff'ffffUL) return CpuSegment.Mapped; // xkuseg
		if (vaddr <= 0x3fff'ffff'ffff'ffffUL) return CpuSegment.Unused;
		if (vaddr <= 0x4000'00ff'ffff'ffffUL) return CpuSegment.Mapped; // xksseg
		if (vaddr <= 0x7fff'ffff'ffff'ffffUL) return CpuSegment.Unused;
		if (vaddr <= 0x8000'0000'ffff'ffffUL) return CpuSegment.Cached32; // xkphys*
		if (vaddr <= 0x87ff'ffff'ffff'ffffUL) return CpuSegment.Unused;
		if (vaddr <= 0x8800'0000'ffff'ffffUL) return CpuSegment.Cached32; // xkphys*
		if (vaddr <= 0x8fff'ffff'ffff'ffffUL) return CpuSegment.Unused;
		if (vaddr <= 0x9000'0000'ffff'ffffUL) return CpuSegment.Direct32; // xkphys*
		if (vaddr <= 0x97ff'ffff'ffff'ffffUL) return CpuSegment.Unused;
		if (vaddr <= 0x9800'0000'ffff'ffffUL) return CpuSegment.Cached32; // xkphys*
		if (vaddr <= 0x9fff'ffff'ffff'ffffUL) return CpuSegment.Unused;
		if (vaddr <= 0xa000'0000'ffff'ffffUL) return CpuSegment.Cached32; // xkphys*
		if (vaddr <= 0xa7ff'ffff'ffff'ffffUL) return CpuSegment.Unused;
		if (vaddr <= 0xa800'0000'ffff'ffffUL) return CpuSegment.Cached32; // xkphys*
		if (vaddr <= 0xafff'ffff'ffff'ffffUL) return CpuSegment.Unused;
		if (vaddr <= 0xb000'0000'ffff'ffffUL) return CpuSegment.Cached32; // xkphys*
		if (vaddr <= 0xb7ff'ffff'ffff'ffffUL) return CpuSegment.Unused;
		if (vaddr <= 0xb800'0000'ffff'ffffUL) return CpuSegment.Cached32; // xkphys*
		if (vaddr <= 0xbfff'ffff'ffff'ffffUL) return CpuSegment.Unused;
		if (vaddr <= 0xc000'00ff'7fff'ffffUL) return CpuSegment.Mapped; // xkseg
		if (vaddr <= 0xffff'ffff'7fff'ffffUL) return CpuSegment.Unused;
		if (vaddr <= 0xffff'ffff'9fff'ffffUL) return CpuSegment.Cached; // ckseg0
		if (vaddr <= 0xffff'ffff'bfff'ffffUL) return CpuSegment.Direct; // ckseg1
		return CpuSegment.Mapped;                                       // ckseg2, ckseg3
	}

	static int SupervisorSegment64(uint64 vaddr)
	{
		if (vaddr <= 0x0000'00ff'ffff'ffffUL) return CpuSegment.Mapped; // xsuseg
		if (vaddr <= 0x3fff'ffff'ffff'ffffUL) return CpuSegment.Unused;
		if (vaddr <= 0x4000'00ff'ffff'ffffUL) return CpuSegment.Mapped; // xsseg
		if (vaddr <= 0xffff'ffff'bfff'ffffUL) return CpuSegment.Unused;
		if (vaddr <= 0xffff'ffff'dfff'ffffUL) return CpuSegment.Mapped; // csseg
		return CpuSegment.Unused;
	}

	static int UserSegment64(uint64 vaddr)
	{
		if (vaddr <= 0x0000'00ff'ffff'ffffUL) return CpuSegment.Mapped; // xuseg
		return CpuSegment.Unused;
	}

	// (the 32-bit supervisor/user segment tables of ares are folded into CpuContext.segment by SetContextMode)

	[Inline] int Segment(uint64 vaddr)
	{
		int segment = context.segment[(int)(vaddr >> 29) & 7];
		if (context.bits == 32) return segment;
		switch (segment)
		{
		case CpuSegment.Kernel64: return KernelSegment64(vaddr);
		case CpuSegment.Supervisor64: return SupervisorSegment64(vaddr);
		case CpuSegment.User64: return UserSegment64(vaddr);
		}
		return CpuSegment.Unused;
	}

	// ares CPU::vaddrAlignedError<Size> (Accuracy::CPU::AddressErrors = on). size is in bytes: 1, 2, 4, 8.
	bool VaddrAlignedError(uint64 vaddr, int size, bool write)
	{
		if ((vaddr & (uint64)(size - 1)) != 0)
		{
			Step(1 * 2);
			AddressException(vaddr);
			if (write) ExcAddressStore();
			else ExcAddressLoad();
			return true;
		}
		if (context.bits == 32 && (uint64)(int64)(int32)vaddr != vaddr)
		{
			Step(1 * 2);
			AddressException(vaddr);
			if (write) ExcAddressStore();
			else ExcAddressLoad();
			return true;
		}
		return false;
	}

	void AddressException(uint64 vaddr)
	{
		scc.badVirtualAddress = vaddr;
		// scc.tlb.virtualAddress.bit(13,39) = vaddr >> 13
		scc.tlb.virtualAddress = (scc.tlb.virtualAddress & ~(0x7ff'ffffUL << 13)) | ((vaddr >> 13) & 0x7ff'ffffUL) << 13;
		scc.tlb.region = (uint8)(vaddr >> 62);
		scc.context.badVirtualAddress = (uint32)(vaddr >> 13) & 0x7ffff;       // n19
		scc.xcontext.badVirtualAddress = (uint32)(vaddr >> 13) & 0x07ff'ffff;   // n27
		scc.xcontext.region = (uint8)(vaddr >> 62);
	}

	// ares CPU::devirtualize<Dir, Size>
	PhysAccess Devirtualize(uint64 vaddr, int size, bool write, bool raiseAlignedError = true)
	{
		if (raiseAlignedError && VaddrAlignedError(vaddr, size, write))
			return default;
		// fast path for RDRAM, which is by far the most accessed memory region
		if (vaddr >= 0xffff'ffff'8000'0000UL && vaddr <= 0xffff'ffff'83ef'ffffUL)
			return PhysAccess(true, true, (uint32)vaddr & 0x3eff'ffff, vaddr);
		switch (Segment(vaddr))
		{
		case CpuSegment.Unused:
			AddressException(vaddr);
			if (write) ExcAddressStore();
			else ExcAddressLoad();
			return default;
		case CpuSegment.Mapped:
			if (write) return TlbStore(vaddr);
			return TlbLoad(vaddr);
		case CpuSegment.Cached:
			return PhysAccess(true, true, (uint32)(vaddr & 0x1fff'ffff), vaddr);
		case CpuSegment.Direct:
			return PhysAccess(true, false, (uint32)(vaddr & 0x1fff'ffff), vaddr);
		case CpuSegment.Cached32:
			return PhysAccess(true, true, (uint32)(vaddr & 0xffff'ffff), vaddr);
		case CpuSegment.Direct32:
			return PhysAccess(true, false, (uint32)(vaddr & 0xffff'ffff), vaddr);
		}
		return default;
	}

	// ---------------------------------------------------------------------------------------------------------------
	// bus access / fetch / read / write

	[Inline] static uint32 ReverseEndianPaddr(uint32 paddr, int size)
	{
		switch (size)
		{
		case 1: return paddr ^ 7;
		case 2: return paddr ^ 6;
		case 4: return paddr ^ 4;
		}
		return paddr;
	}

	uint64 BusRead(int size, uint32 address)
	{
		return mBus.Read(size, address, RBusDevice.VR4300_UNCACHED);
	}

	void BusWrite(int size, uint32 address, uint64 data)
	{
		// data is passed through unmasked like ares (SB/SH hand over rt.u32, the devices shift it into their lane)
		mBus.Write(size, address, data, RBusDevice.VR4300_UNCACHED);
	}

	// ares CPU::fetch(PhysAccess); the access has been verified to be valid
	uint32 Fetch(PhysAccess access)
	{
		Step(1 * 2);
		uint32 paddr = access.paddr;
		if (LittleEndian) paddr = ReverseEndianPaddr(paddr, 4);
		if (access.cache) return IcacheFetch(access.vaddr, paddr);
		return (uint32)BusRead(4, paddr);
	}

	// ares CPU::read<Size>(PhysAccess)
	bool ReadAccess(PhysAccess access, int size, out uint64 data)
	{
		if (!access.found) { data = 0; return false; }
		uint32 paddr = access.paddr;
		if (LittleEndian) paddr = ReverseEndianPaddr(paddr, size);
		if (access.cache) data = DcacheRead(access.vaddr, paddr, size);
		else data = BusRead(size, paddr);
		return true;
	}

	// ares CPU::write<Size>(PhysAccess, data)
	bool WriteAccess(PhysAccess access, int size, uint64 data)
	{
		if (!access.found) return false;
		uint32 paddr = access.paddr;
		if (LittleEndian) paddr = ReverseEndianPaddr(paddr, size);
		if (access.cache) DcacheWrite(access.vaddr, paddr, size, data);
		else BusWrite(size, paddr, data);
		return true;
	}

	// ares CPU::read<Size>(vaddr)
	[Inline] bool MemRead(uint64 vaddr, int size, out uint64 data)
	{
		// fast path = Devirtualize's kseg0-RDRAM shortcut (aligned, cached, big-endian)
		if (vaddr - 0xffff'ffff'8000'0000UL <= 0x03ef'ffffUL && (vaddr & (uint64)(size - 1)) == 0 && context.bigEndian)
		{
			data = DcacheRead(vaddr, (uint32)vaddr & 0x3eff'ffff, size);
			return true;
		}
		return ReadAccess(Devirtualize(vaddr, size, false), size, out data);
	}

	// ares CPU::write<Size>(vaddr, data, alignedError)
	[Inline] bool MemWrite(uint64 vaddr, int size, uint64 data, bool alignedError = true)
	{
		if (vaddr - 0xffff'ffff'8000'0000UL <= 0x03ef'ffffUL && (vaddr & (uint64)(size - 1)) == 0 && context.bigEndian)
		{
			DcacheWrite(vaddr, (uint32)vaddr & 0x3eff'ffff, size, data);
			return true;
		}
		return WriteAccess(Devirtualize(vaddr, size, true, alignedError), size, data);
	}

	// ---------------------------------------------------------------------------------------------------------------
	// instruction cache (cpu.hpp InstructionCache)

	void IcachePower()
	{
		for (int i = 0; i < 512; i++) mIcTag[i] = 0;
		for (int i = 0; i < 4096; i++) mIcWords[i] = 0;
	}

	[Inline] static uint32 IcIndex(int line) => (uint32)((line << 5) & 0xfe0);

	void IcacheFill(int line, uint32 paddr)
	{
		Step(48 * 2);
		uint32 tag = paddr & ~0x0000'0fffU;
		mIcTag[line] = tag | 1;
		mBus.ReadBurst(Sz.ICache, tag | IcIndex(line), &mIcWords[line * 8]);
	}

	void IcacheWriteBack(int line)
	{
		Step(48 * 2);
		uint32 tag = mIcTag[line] & ~0x0000'0fffU;
		mBus.WriteBurst(Sz.ICache, tag | IcIndex(line), &mIcWords[line * 8]);
	}

	[Inline] bool IcacheHit(int line, uint32 paddr)
	{
		uint32 tk = mIcTag[line];
		return (tk & 1) != 0 && (tk & ~1U) == (paddr & ~0x0000'0fffU);
	}

	[Inline] static int IcacheLine(uint64 vaddr) => (int)((vaddr >> 5) & 0x1ff);

	uint32 IcacheFetch(uint64 vaddr, uint32 paddr)
	{
		int line = IcacheLine(vaddr);
		if (!IcacheHit(line, paddr)) IcacheFill(line, paddr);
		return mIcWords[line * 8 + (int)((paddr >> 2) & 7)];
	}

	// ---------------------------------------------------------------------------------------------------------------
	// data cache (dcache.cpp)

	void DcachePower()
	{
		for (int i = 0; i < 512; i++) { mDcTag[i] = 0; mDcDirty[i] = 0; }
		for (int i = 0; i < 2048; i++) mDcWords[i] = 0;
	}

	[Inline] static uint32 DcIndex(int line) => (uint32)((line << 4) & 0xff0);
	[Inline] static int DcacheLine(uint64 vaddr) => (int)((vaddr >> 4) & 0x1ff);

	[Inline] bool DcacheHit(int line, uint32 paddr)
	{
		uint32 tk = mDcTag[line];
		return (tk & 1) != 0 && (tk & ~1U) == (paddr & ~0x0000'0fffU);
	}

	void DcacheFill(int line, uint32 paddr)
	{
		Step(40 * 2);
		uint32 tag = paddr & ~0x0000'0fffU;
		mDcDirty[line] = 0;
		mDcTag[line] = tag;
		bool ok = mBus.ReadBurst(Sz.DCache, tag | DcIndex(line), &mDcWords[line * 4]);
		if (ok) mDcTag[line] |= 1;
		else mDcTag[line] &= ~1U;
	}

	void DcacheWriteBack(int line)
	{
		Step(40 * 2);
		uint32 tag = mDcTag[line] & ~0x0000'0fffU;
		mBus.WriteBurst(Sz.DCache, tag | DcIndex(line), &mDcWords[line * 4]);
	}

	uint64 DcacheLineRead(int line, uint32 paddr, int size)
	{
		int b = line * 4;
		switch (size)
		{
		case 1: return (mDcWords[b + (int)((paddr >> 2) & 3)] >> (int)((3 - (paddr & 3)) * 8)) & 0xff;
		case 2: return (mDcWords[b + (int)((paddr >> 2) & 3)] >> (int)((2 - (paddr & 2)) * 8)) & 0xffff;
		case 4: return mDcWords[b + (int)((paddr >> 2) & 3)];
		default:
			uint64 upper = mDcWords[b + (int)((paddr >> 2) & 2 | 0)];
			uint64 lower = mDcWords[b + (int)((paddr >> 2) & 2 | 1)];
			return upper << 32 | lower;
		}
	}

	void DcacheLineWrite(int line, uint32 paddr, int size, uint64 data)
	{
		int b = line * 4;
		switch (size)
		{
		case 1:
			int shift = (int)((3 - (paddr & 3)) * 8);
			int i = b + (int)((paddr >> 2) & 3);
			mDcWords[i] = (mDcWords[i] & ~(0xffU << shift)) | ((uint32)data & 0xff) << shift;
		case 2:
			int shift = (int)((2 - (paddr & 2)) * 8);
			int i = b + (int)((paddr >> 2) & 3);
			mDcWords[i] = (mDcWords[i] & ~(0xffffU << shift)) | ((uint32)data & 0xffff) << shift;
		case 4:
			mDcWords[b + (int)((paddr >> 2) & 3)] = (uint32)data;
		default:
			mDcWords[b + (int)((paddr >> 2) & 2 | 0)] = (uint32)(data >> 32);
			mDcWords[b + (int)((paddr >> 2) & 2 | 1)] = (uint32)data;
		}
		mDcDirty[line] |= (uint16)((((1 << size) - 1) << (int)(paddr & 0xF)) & 0xffff);
	}

	uint64 DcacheRead(uint64 vaddr, uint32 paddr, int size)
	{
		int line = DcacheLine(vaddr);
		if (!DcacheHit(line, paddr))
		{
			if ((mDcTag[line] & 1) != 0 && mDcDirty[line] != 0)
				DcacheWriteBack(line);
			DcacheFill(line, paddr);
		}
		else
		{
			Step(1 * 2);
		}
		return DcacheLineRead(line, paddr, size);
	}

	void DcacheWrite(uint64 vaddr, uint32 paddr, int size, uint64 data)
	{
		int line = DcacheLine(vaddr);
		if (!DcacheHit(line, paddr))
		{
			if ((mDcTag[line] & 1) != 0 && mDcDirty[line] != 0)
				DcacheWriteBack(line);
			DcacheFill(line, paddr);
		}
		else
		{
			Step(1 * 2);
		}
		DcacheLineWrite(line, paddr, size, data);
	}

	// ---------------------------------------------------------------------------------------------------------------
	// TLB (tlb.cpp)

	// ares TLB::load(vaddr, entry): returns true if `entry` matches (result may still be an exception: access.found == false)
	bool TlbLoadEntry(uint64 vaddr, int index, out PhysAccess access)
	{
		access = default;
		ref TlbEntry entry = ref tlb.entry[index];
		if (!entry.globals && entry.addressSpaceID != scc.tlb.addressSpaceID) return false;
		if ((vaddr & entry.addressMaskHi) != entry.virtualAddress) return false;
		if ((vaddr >> 62) != entry.region) return false;
		int lo = (vaddr & entry.addressSelect) != 0 ? 1 : 0;
		if (!entry.valid[lo])
		{
			AddressException(vaddr);
			ExcTlbLoadInvalid();
			return true;
		}
		tlb.physicalAddress = (uint32)(entry.physicalAddress[lo] + (vaddr & entry.addressMaskLo));
		access = PhysAccess(true, entry.cacheAlgorithm[lo] != 2, tlb.physicalAddress, vaddr);
		return true;
	}

	PhysAccess TlbLoad(uint64 vaddr)
	{
		PhysAccess access;
		for (int c = 0; c < 4; c++)
		{
			if (tlb.cacheIndex[c] < 0) continue;
			if (TlbLoadEntry(vaddr, tlb.cacheIndex[c], out access))
			{
				tlb.cacheFrequency[c]++;
				return access;
			}
		}

		for (int i = 0; i < CpuTlb.Entries; i++)
		{
			if (TlbLoadEntry(vaddr, i, out access))
			{
				TlbCacheInsert(i);
				return access;
			}
		}

		AddressException(vaddr);
		ExcTlbLoadMiss();
		return default;
	}

	bool TlbStoreEntry(uint64 vaddr, int index, out PhysAccess access)
	{
		access = default;
		ref TlbEntry entry = ref tlb.entry[index];
		if (!entry.globals && entry.addressSpaceID != scc.tlb.addressSpaceID) return false;
		if ((vaddr & entry.addressMaskHi) != entry.virtualAddress) return false;
		if ((vaddr >> 62) != entry.region) return false;
		int lo = (vaddr & entry.addressSelect) != 0 ? 1 : 0;
		if (!entry.valid[lo])
		{
			AddressException(vaddr);
			ExcTlbStoreInvalid();
			return true;
		}
		if (!entry.dirty[lo])
		{
			AddressException(vaddr);
			ExcTlbModification();
			return true;
		}
		tlb.physicalAddress = (uint32)(entry.physicalAddress[lo] + (vaddr & entry.addressMaskLo));
		access = PhysAccess(true, entry.cacheAlgorithm[lo] != 2, tlb.physicalAddress, vaddr);
		return true;
	}

	PhysAccess TlbStore(uint64 vaddr)
	{
		PhysAccess access;
		for (int c = 0; c < 4; c++)
		{
			if (tlb.cacheIndex[c] < 0) continue;
			if (TlbStoreEntry(vaddr, tlb.cacheIndex[c], out access))
			{
				tlb.cacheFrequency[c]++;
				return access;
			}
		}

		for (int i = 0; i < CpuTlb.Entries; i++)
		{
			if (TlbStoreEntry(vaddr, i, out access))
			{
				TlbCacheInsert(i);
				return access;
			}
		}

		AddressException(vaddr);
		ExcTlbStoreMiss();
		return default;
	}

	// ares TLB::TlbCache::insert / refresh
	void TlbCacheInsert(int entryIndex)
	{
		tlb.cacheIndex[TlbCacheRefresh()] = entryIndex;
	}

	int TlbCacheRefresh()
	{
		int leastUsed = 0;
		int index = 0;
		for (int n = 0; n < 4; n++)
		{
			if (tlb.cacheFrequency[n] < tlb.cacheFrequency[leastUsed])
			{
				index = n;
				leastUsed = n;
			}
		}
		tlb.cacheIndex[leastUsed] = -1;
		tlb.cacheFrequency[leastUsed] = 0;
		return index;
	}
}
