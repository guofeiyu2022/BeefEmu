// Ported from ares (ISC license), ares/ares/memory/memory.hpp
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
using System;

namespace BeefEmu.GBA;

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
