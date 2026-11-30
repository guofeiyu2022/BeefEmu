// Ported from ares (ISC license), ares/ares/memory/{memory,readable,writable}.hpp
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
using System;

namespace BeefEmu.FC;

static class Mem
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

// Memory::Readable<n8> / Memory::Writable<n8>: backing store is rounded up to a power of two and
// every access is masked, so banks beyond the image size wrap exactly like on ares.
class ByteMem
{
	public uint8[] mData ~ delete _;
	public uint32 mSize;
	public uint32 mMask;

	public bool IsPresent => mData != null;
	public uint32 Size => mSize;

	public void Allocate(uint32 size, uint8 fill = 0xff)
	{
		delete mData;
		mData = null;
		mSize = 0;
		mMask = 0;
		if (size == 0) return;
		mSize = size;
		mMask = Mem.Round(size) - 1;
		mData = new uint8[mMask + 1];
		for (int i = 0; i < mData.Count; i++) mData[i] = fill;
	}

	// Copy a ROM image in and mirror the tail up to the rounded size (Readable::load).
	public void Load(Span<uint8> src)
	{
		if (mSize == 0) Allocate((uint32)src.Length);
		uint32 n = Math.Min((uint32)src.Length, mSize);
		for (uint32 i = 0; i < n; i++) mData[i] = src[i];
		for (uint32 a = mSize; a <= mMask; a++)
			mData[a] = mData[Mem.Mirror(a, mSize)];
	}

	public void Fill(uint8 v)
	{
		for (uint32 a = 0; a < mSize; a++) mData[a] = v;
	}

	[Inline] public uint8 Read(uint32 address) => mData[address & mMask];
	[Inline] public void Write(uint32 address, uint8 data) { mData[address & mMask] = data; }
}
