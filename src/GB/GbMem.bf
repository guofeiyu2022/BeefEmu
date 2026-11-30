// Ported from ares (ISC license), ares/ares/memory/{readable,writable}.hpp
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
using System;

namespace BeefEmu.GB;

static class GbMem
{
	// Smallest power of two >= x (nall bit::round)
	public static uint32 Round(uint32 x)
	{
		if (x <= 1) return 1;
		uint32 r = 1;
		while (r < x) r <<= 1;
		return r;
	}

	// ares Memory::mirror(): maps an address beyond a non power-of-two size back into the image.
	public static uint32 Mirror(uint32 address, uint32 size)
	{
		var address, size;
		if (size == 0) return 0;
		uint32 b = 0;
		uint32 mask = 1U << 31;
		while (address >= size)
		{
			while ((address & mask) == 0) mask >>= 1;
			address -= mask;
			if (size > mask)
			{
				size -= mask;
				b += mask;
			}
			mask >>= 1;
		}
		return b + address;
	}
}

// Memory::Readable / Memory::Writable of ares in one class: the backing array is rounded up to a power of two and
// every access is masked, so odd-sized ROM images mirror like on hardware.
class GbMemory
{
	public uint8[] mData ~ delete _;
	public uint32 mSize;
	public uint32 mMask;

	public bool IsAllocated => mData != null;
	public uint32 Size => mSize;

	public void Reset()
	{
		delete mData;
		mData = null;
		mSize = 0;
		mMask = 0;
	}

	public void Allocate(uint32 size, uint8 fill = 0xff)
	{
		if (size == 0) { Reset(); return; }
		delete mData;
		mSize = size;
		mMask = GbMem.Round(size) - 1;
		mData = new uint8[mMask + 1];
		for (uint32 i = 0; i <= mMask; i++) mData[i] = fill;
	}

	// copies as many bytes as fit, then mirrors the image into the padding up to the power of two
	public void Load(Span<uint8> src)
	{
		if (mSize == 0) Allocate((uint32)src.Length);
		uint32 n = Math.Min((uint32)src.Length, mSize);
		for (uint32 i = 0; i < n; i++) mData[i] = src[i];
		for (uint32 a = mSize; a <= mMask; a++) mData[a] = mData[GbMem.Mirror(a, mSize)];
	}

	[Inline] public uint8 Read(uint32 address) => mData[address & mMask];
	[Inline] public void Write(uint32 address, uint8 data) { mData[address & mMask] = data; }
}
