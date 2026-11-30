// Texture sampling, perspective divide, interpolation, LOD. Derived from ParaLLEl-RDP (MIT license,
// Copyright (c) 2020 Themaister): shaders/texture.h, perspective.h, interpolation.h. See ../../LICENSE-parallel-rdp.txt.
using System;

namespace BeefEmu.N64;

extension RdpRenderer
{
	// perspective.h: (reciprocal, slope) table
	static readonly int32[64] sPerspX = .(
		0x4000, 0x3f04, 0x3e10, 0x3d22, 0x3c3c, 0x3b5d, 0x3a83, 0x39b1,
		0x38e4, 0x381c, 0x375a, 0x369d, 0x35e5, 0x3532, 0x3483, 0x33d9,
		0x3333, 0x3291, 0x31f4, 0x3159, 0x30c3, 0x3030, 0x2fa1, 0x2f15,
		0x2e8c, 0x2e06, 0x2d83, 0x2d03, 0x2c86, 0x2c0b, 0x2b93, 0x2b1e,
		0x2aab, 0x2a3a, 0x29cc, 0x2960, 0x28f6, 0x288e, 0x2828, 0x27c4,
		0x2762, 0x2702, 0x26a4, 0x2648, 0x25ed, 0x2594, 0x253d, 0x24e7,
		0x2492, 0x243f, 0x23ee, 0x239e, 0x234f, 0x2302, 0x22b6, 0x226c,
		0x2222, 0x21da, 0x2193, 0x214d, 0x2108, 0x20c5, 0x2082, 0x2041);
	static readonly int32[64] sPerspY = .(
		-252 * 4, -244 * 4, -238 * 4, -230 * 4, -223 * 4, -218 * 4, -210 * 4, -205 * 4,
		-200 * 4, -194 * 4, -189 * 4, -184 * 4, -179 * 4, -175 * 4, -170 * 4, -166 * 4,
		-162 * 4, -157 * 4, -155 * 4, -150 * 4, -147 * 4, -143 * 4, -140 * 4, -137 * 4,
		-134 * 4, -131 * 4, -128 * 4, -125 * 4, -123 * 4, -120 * 4, -117 * 4, -115 * 4,
		-113 * 4, -110 * 4, -108 * 4, -106 * 4, -104 * 4, -102 * 4, -100 * 4, -98 * 4,
		-96 * 4, -94 * 4, -92 * 4, -91 * 4, -89 * 4, -87 * 4, -86 * 4, -85 * 4,
		-83 * 4, -81 * 4, -80 * 4, -79 * 4, -77 * 4, -76 * 4, -74 * 4, -74 * 4,
		-72 * 4, -71 * 4, -70 * 4, -69 * 4, -67 * 4, -67 * 4, -65 * 4, -65 * 4);

	// ---- perspective.h ----
	// s16 divided by s1.15
	public static void PerspectiveDivide(int32 s, int32 t, int32 wIn, ref bool overflow, out int32 so, out int32 to)
	{
		int32 w = wIn;
		bool wCarry = w <= 0;
		w &= 0x7fff;

		int32 shift = RdpC.Min(14 - RdpC.FindMsb(w), 14);
		int32 normout = (w << shift) & 0x3fff;
		int32 wnorm = normout & 0xff;
		int32 rcp = ((sPerspY[normout >> 8] * wnorm) >> 10) + sPerspX[normout >> 8];

		int32 prodX = s * rcp;
		int32 prodY = t * rcp;

		int32 tempMask = ((1 << 30) - 1) & -((1 << 29) >> shift);
		int32 oobX = prodX & tempMask;
		int32 oobY = prodY & tempMask;

		int32 tempX, tempY;
		if (shift != 14)
		{
			prodX = prodX >> (13 - shift);
			prodY = prodY >> (13 - shift);
			tempX = prodX;
			tempY = prodY;
		}
		else
		{
			tempX = prodX << 1;
			tempY = prodY << 1;
		}

		if (oobX != 0 || oobY != 0)
		{
			if (oobX != tempMask && oobX != 0)
			{
				if ((prodX & (1 << 29)) == 0) tempX = 0x7fff; else tempX = -0x8000;
				overflow = true;
			}
			if (oobY != tempMask && oobY != 0)
			{
				if ((prodY & (1 << 29)) == 0) tempY = 0x7fff; else tempY = -0x8000;
				overflow = true;
			}
		}

		if (wCarry)
		{
			tempX = 0x7fff;
			tempY = 0x7fff;
			overflow = true;
		}

		// Perspective divide produces a 17-bit signed coordinate, which is later clamped to 16-bit signed.
		// However, the LOD computation happens in 17 bits ...
		so = RdpC.Clamp(tempX, -0x10000, 0xffff);
		to = RdpC.Clamp(tempY, -0x10000, 0xffff);
	}

	// ---- interpolation.h ----
	static void InterpolateRgba(int32* rgba, int32* drgbaDx, int32* drgbaDy, int32 dx, int32 coverage, out RdpIv4 outc)
	{
		int32 firstCoverage = RdpC.FindLsb(coverage);
		int32 yoff = firstCoverage >> 1;
		int32 xoff = ((firstCoverage & 1) << 1) + (yoff & 1);

		int32[4] res = ?;
		for (int i < 4)
		{
			int32 v = rgba[i] + (drgbaDx[i] & ~0x1f) * dx;
			// RGBA is interpolated to 9-bit. The last bit is used to deal with clamping.
			int32 snapped = v >> 14;
			snapped <<= 2;
			snapped += xoff * (drgbaDx[i] >> 14) + yoff * (drgbaDy[i] >> 14);
			snapped >>= 4;
			res[i] = RdpC.Clamp9(snapped);
		}
		outc = .(res[0], res[1], res[2], res[3]);
	}

	static void InterpolateStCopy(RdpSpan* span, int32* dstzwDx, int32 x, bool perspective, bool flip, int32 dxMask, int32 dxShift,
		out int32 sOut, out int32 tOut, out int32 sOffset)
	{
		int32 dx = flip ? (x - span.startX) : (span.endX - x);
		int32 snappedDx = dx & dxMask;
		sOffset = dx - snappedDx;
		int32 lerpDx = (dx >> dxShift) * (flip ? 1 : -1);
		int32 s = (span.stzw[0] + (dstzwDx[0] & ~0x1f) * lerpDx) >> 16;
		int32 t = (span.stzw[1] + (dstzwDx[1] & ~0x1f) * lerpDx) >> 16;
		int32 w = (span.stzw[3] + (dstzwDx[3] & ~0x1f) * lerpDx) >> 16;
		if (perspective)
		{
			bool ov = false;
			PerspectiveDivide(s, t, w, ref ov, out sOut, out tOut);
		}
		else
		{
			sOut = s;
			tOut = t;
		}
	}

	static void InterpolateStSingle(int32* stzw, int32* dstzwDx, int32 dx, bool perspective, out int32 sOut, out int32 tOut)
	{
		int32 s = (stzw[0] + (dstzwDx[0] & ~0x1f) * dx) >> 16;
		int32 t = (stzw[1] + (dstzwDx[1] & ~0x1f) * dx) >> 16;
		int32 w = (stzw[3] + (dstzwDx[3] & ~0x1f) * dx) >> 16;
		if (perspective)
		{
			bool ov = false;
			PerspectiveDivide(s, t, w, ref ov, out sOut, out tOut);
		}
		else
		{
			sOut = s;
			tOut = t;
		}
	}

	// ---- texture.h ----
	[Inline] static int32 TexelMaskS(ref RdpTile tile, int32 sIn)
	{
		int32 s = sIn;
		if (tile.maskS != 0)
		{
			int32 mask = 1 << tile.maskS;
			if ((tile.flags & RdpC.TileMirrorS) != 0)
				s ^= RdpC.Max((s & mask) - 1, 0);
			s &= mask - 1;
		}
		return s;
	}

	[Inline] static int32 TexelMaskT(ref RdpTile tile, int32 tIn)
	{
		int32 t = tIn;
		if (tile.maskT != 0)
		{
			int32 mask = 1 << tile.maskT;
			if ((tile.flags & RdpC.TileMirrorT) != 0)
				t ^= RdpC.Max((t & mask) - 1, 0);
			t &= mask - 1;
		}
		return t;
	}

	[Inline] static RdpIv4 ConvertRgba16(uint32 word)
	{
		int32 r = (int32)((word >> 11) & 31);
		int32 g = (int32)((word >> 6) & 31);
		int32 b = (int32)((word >> 1) & 31);
		r = (r << 3) | (r >> 2);
		g = (g << 3) | (g >> 2);
		b = (b << 3) | (b >> 2);
		int32 a = (int32)(word & 1) * 0xff;
		return .(r, g, b, a);
	}

	[Inline] static RdpIv4 ConvertIa16(uint32 word)
	{
		int32 intensity = (int32)(word >> 8);
		int32 alpha = (int32)(word & 0xff);
		return .(intensity, intensity, intensity, alpha);
	}

	[Inline] uint32 Tmem8At(uint32 i) => mTmem8[i & 0xfff];
	[Inline] uint32 Tmem16At(uint32 i) => mTmem16[i & 0x7ff];

	RdpIv4 TexelRgba4(ref RdpTile tile, int32 s, int32 t)
	{
		uint32 su = (uint32)s, tu = (uint32)t;
		uint32 byteOffset = tile.offset + tile.stride * tu;
		byteOffset += su >> 1;
		byteOffset &= 0xfff;
		uint32 shift = (~su & 1) * 4;
		uint32 index = byteOffset;
		index ^= (tu & 1) << 2;
		index ^= 3;
		uint32 word = Tmem8At(index);
		word = (word >> shift) & 0xf;
		word |= word << 4;
		return .((int32)word, (int32)word, (int32)word, (int32)word);
	}

	RdpIv4 TexelIa4(ref RdpTile tile, int32 s, int32 t)
	{
		uint32 su = (uint32)s, tu = (uint32)t;
		uint32 byteOffset = tile.offset + tile.stride * tu;
		byteOffset += su >> 1;
		byteOffset &= 0xfff;
		uint32 shift = (~su & 1) * 4;
		uint32 index = byteOffset;
		index ^= (tu & 1) << 2;
		index ^= 3;
		uint32 word = Tmem8At(index);
		word = (word >> shift) & 0xf;
		uint32 intensity = word & 0xe;
		intensity = (intensity << 4) | (intensity << 1) | (intensity >> 2);
		return .((int32)intensity, (int32)intensity, (int32)intensity, (int32)(word & 1) * 0xff);
	}

	RdpIv4 TexelCi4(ref RdpTile tile, int32 s, int32 t, uint32 pal)
	{
		uint32 su = (uint32)s, tu = (uint32)t;
		uint32 byteOffset = tile.offset + tile.stride * tu;
		byteOffset += su >> 1;
		byteOffset &= 0xfff;
		uint32 shift = (~su & 1) * 4;
		uint32 index = byteOffset;
		index ^= (tu & 1) << 2;
		index ^= 3;
		uint32 word = Tmem8At(index);
		word = (word >> shift) & 0xf;
		word |= pal << 4;
		return .((int32)word, (int32)word, (int32)word, (int32)word);
	}

	RdpIv4 TexelCi4Tlut(ref RdpTile tile, int32 s, int32 t, uint32 pal, uint32 lutOffset, uint32 addrXor, bool tlutType)
	{
		uint32 su = (uint32)s, tu = (uint32)t;
		uint32 byteOffset = tile.offset + tile.stride * tu;
		byteOffset += su >> 1;
		byteOffset &= 0x7ff;
		uint32 shift = (~su & 1) * 4;
		uint32 index = byteOffset;
		index ^= (tu & 1) << 2;
		index ^= 3;
		uint32 word = Tmem8At(index);
		word = (word >> shift) & 0xf;
		word |= pal << 4;
		uint32 lutEntry = (word << 2) + lutOffset;
		lutEntry ^= addrXor;
		word = Tmem16At(0x400 | lutEntry);
		return tlutType ? ConvertIa16(word) : ConvertRgba16(word);
	}

	RdpIv4 TexelCi8Tlut(ref RdpTile tile, int32 s, int32 t, uint32 lutOffset, uint32 addrXor, bool tlutType)
	{
		uint32 su = (uint32)s, tu = (uint32)t;
		uint32 byteOffset = tile.offset + tile.stride * tu;
		byteOffset += su;
		byteOffset &= 0x7ff;
		uint32 index = byteOffset;
		index ^= (tu & 1) << 2;
		index ^= 3;
		uint32 word = Tmem8At(index);
		uint32 lutEntry = (word << 2) + lutOffset;
		lutEntry ^= addrXor;
		word = Tmem16At(0x400 | lutEntry);
		return tlutType ? ConvertIa16(word) : ConvertRgba16(word);
	}

	RdpIv4 TexelCi32(ref RdpTile tile, int32 s, int32 t)
	{
		uint32 su = (uint32)s, tu = (uint32)t;
		uint32 byteOffset = tile.offset + tile.stride * tu;
		byteOffset += su * 2;
		byteOffset &= 0xfff;
		uint32 index = byteOffset >> 1;
		index ^= (tu & 1) << 1;
		index ^= 1;
		uint32 word = Tmem16At(index);
		int32 hi = (int32)(word >> 8), lo = (int32)(word & 0xff);
		return .(hi, lo, hi, lo);
	}

	RdpIv4 TexelCi32Tlut(ref RdpTile tile, int32 s, int32 t, uint32 lutOffset, uint32 addrXor, bool tlutType)
	{
		uint32 su = (uint32)s, tu = (uint32)t;
		uint32 byteOffset = tile.offset + tile.stride * tu;
		byteOffset += su * 2;
		byteOffset &= 0x7ff;
		uint32 index = byteOffset >> 1;
		index ^= (tu & 1) << 1;
		index ^= 1;
		uint32 word = Tmem16At(index);
		uint32 lutEntry = ((word >> 6) & ~3U) + lutOffset;
		lutEntry ^= addrXor;
		word = Tmem16At(0x400 | lutEntry);
		return tlutType ? ConvertIa16(word) : ConvertRgba16(word);
	}

	RdpIv4 TexelRgba8(ref RdpTile tile, int32 s, int32 t)
	{
		uint32 su = (uint32)s, tu = (uint32)t;
		uint32 byteOffset = tile.offset + tile.stride * tu;
		byteOffset += su;
		byteOffset &= 0xfff;
		uint32 index = byteOffset;
		index ^= (tu & 1) << 2;
		index ^= 3;
		let word = (int32)Tmem8At(index);
		return .(word, word, word, word);
	}

	RdpIv4 TexelIa8(ref RdpTile tile, int32 s, int32 t)
	{
		uint32 su = (uint32)s, tu = (uint32)t;
		uint32 byteOffset = tile.offset + tile.stride * tu;
		byteOffset += su;
		byteOffset &= 0xfff;
		uint32 index = byteOffset;
		index ^= (tu & 1) << 2;
		index ^= 3;
		uint32 word = Tmem8At(index);
		uint32 intensity = word >> 4;
		uint32 alpha = word & 0xf;
		alpha |= alpha << 4;
		intensity |= intensity << 4;
		return .((int32)intensity, (int32)intensity, (int32)intensity, (int32)alpha);
	}

	RdpIv4 TexelYuv16(ref RdpTile tile, int32 s, int32 t, uint32 chromaX)
	{
		uint32 su = (uint32)s, tu = (uint32)t;
		uint32 byteOffset = tile.offset + tile.stride * tu;
		uint32 byteOffsetLuma = byteOffset + su;
		byteOffsetLuma &= 0x7ff;
		uint32 byteOffsetChroma = byteOffset + chromaX * 2;
		byteOffsetChroma &= 0x7ff;

		uint32 indexLuma = byteOffsetLuma;
		indexLuma ^= (tu & 1) << 2;
		indexLuma ^= 3;

		uint32 indexChroma = byteOffsetChroma >> 1;
		indexChroma ^= (tu & 1) << 1;
		indexChroma ^= 1;

		int32 luma = (int32)mTmem8[(indexLuma | 0x800) & 0xfff];
		uint32 chroma = Tmem16At(indexChroma);
		int32 u = (int32)((chroma >> 8) & 0xff);
		int32 v = (int32)((chroma >> 0) & 0xff);
		return .(u - 0x80, v - 0x80, luma, luma);
	}

	RdpIv4 TexelRgba16(ref RdpTile tile, int32 s, int32 t)
	{
		uint32 su = (uint32)s, tu = (uint32)t;
		uint32 byteOffset = tile.offset + tile.stride * tu;
		byteOffset += su * 2;
		byteOffset &= 0xfff;
		uint32 index = byteOffset >> 1;
		index ^= (tu & 1) << 1;
		index ^= 1;
		return ConvertRgba16(Tmem16At(index));
	}

	RdpIv4 TexelIa16(ref RdpTile tile, int32 s, int32 t)
	{
		uint32 su = (uint32)s, tu = (uint32)t;
		uint32 byteOffset = tile.offset + tile.stride * tu;
		byteOffset += su * 2;
		byteOffset &= 0xfff;
		uint32 index = byteOffset >> 1;
		index ^= (tu & 1) << 1;
		index ^= 1;
		return ConvertIa16(Tmem16At(index));
	}

	RdpIv4 TexelRgba32(ref RdpTile tile, int32 s, int32 t)
	{
		uint32 su = (uint32)s, tu = (uint32)t;
		uint32 byteOffset = tile.offset + tile.stride * tu;
		byteOffset += su * 2;
		byteOffset &= 0x7ff;
		uint32 index = byteOffset >> 1;
		index ^= (tu & 1) << 1;
		index ^= 1;
		uint32 lower = Tmem16At(index);
		uint32 upper = Tmem16At(index | 0x400);
		return .((int32)(lower >> 8), (int32)(lower & 0xff), (int32)(upper >> 8), (int32)(upper & 0xff));
	}

	static int32 ClampAndShiftCoord(bool clampBit, int32 coordIn, int32 lo, int32 hi, int32 shift)
	{
		// Clamp 17-bit coordinate to 16-bit coordinate here.
		int32 coord = RdpC.Clamp(coordIn, -0x8000, 0x7fff);

		if (shift < 11)
			coord >>= shift;
		else
		{
			coord <<= (32 - shift);
			coord >>= 16;
		}

		if (clampBit)
		{
			bool clampHi = (coord >> 3) >= hi;
			if (clampHi)
				coord = (((hi >> 2) - (lo >> 2)) & 0x3ff) << 5;
			else
				coord = RdpC.Max(coord - (lo << 3), 0);
		}
		else
			coord -= lo << 3;

		return coord;
	}

	static int32 ShiftCoord(int32 coordIn, int32 lo, int32 shift)
	{
		int32 coord = RdpC.Clamp(coordIn, -0x8000, 0x7fff);
		if (shift < 11)
			coord >>= shift;
		else
		{
			coord <<= (32 - shift);
			coord >>= 16;
		}
		coord -= lo << 3;
		return coord;
	}

	// The copy pipe reads 4x16 words.
	int32 SampleTextureCopyWord(ref RdpTile tile, int32 sIn, int32 tIn, int32 sOffset, bool tlut)
	{
		bool highWord = sOffset < 2;
		bool replicate8bpp = highWord && tile.size != 2 && !tlut;
		int32 samp;

		int32 sShamt = RdpC.Min(tile.size, 2);
		bool largeTexel = tile.size == 3;
		uint32 idxMask = (largeTexel || tlut) ? 0x3ff : 0x7ff;

		if (replicate8bpp)
		{
			// The high word of 8-bpp replication is special in the sense that we sample 8-bpp correctly.
			int32 sx = sIn + 2 * sOffset;
			int32 s0 = TexelMaskS(ref tile, sx);
			int32 s1 = TexelMaskS(ref tile, sx + 1);
			int32 t = TexelMaskT(ref tile, tIn);

			uint32 tbase = tile.offset + tile.stride * (uint32)t;
			uint32 nib0 = (tbase * 2 + ((uint32)s0 << sShamt)) & 0x1fff;
			uint32 nib1 = (tbase * 2 + ((uint32)s1 << sShamt)) & 0x1fff;
			nib0 ^= ((uint32)t & 1) * 8;
			nib1 ^= ((uint32)t & 1) * 8;
			uint32 index0 = (nib0 >> 2) & idxMask;
			uint32 index1 = (nib1 >> 2) & idxMask;
			int32 samp0 = (int32)Tmem16At(index0 ^ 1);
			int32 samp1 = (int32)Tmem16At(index1 ^ 1);

			if (tile.size == 1)
			{
				samp0 >>= 8 - 4 * (int32)(nib0 & 2);
				samp1 >>= 8 - 4 * (int32)(nib1 & 2);
				samp0 &= 0xff;
				samp1 &= 0xff;
			}
			else if (tile.size == 0)
			{
				samp0 >>= 12 - 4 * (int32)(nib0 & 3);
				samp1 >>= 12 - 4 * (int32)(nib1 & 3);
				samp0 = (samp0 & 0xf) * 0x11;
				samp1 = (samp1 & 0xf) * 0x11;
			}
			else
			{
				samp0 >>= 8;
				samp1 >>= 8;
			}
			samp = (samp0 << 8) | samp1;
		}
		else
		{
			int32 sx = sIn + sOffset;
			int32 s = TexelMaskS(ref tile, sx);
			int32 t = TexelMaskT(ref tile, tIn);

			uint32 tbase = tile.offset + tile.stride * (uint32)t;
			uint32 nibbleOffset = (tbase * 2 + ((uint32)s << sShamt)) & 0x1fff;
			nibbleOffset ^= ((uint32)t & 1) * 8;

			uint32 index = nibbleOffset >> 2;
			index &= idxMask;
			samp = (int32)Tmem16At(index ^ 1);

			if (tlut)
			{
				if (tile.size == 0)
				{
					samp >>= 12 - 4 * (int32)(nibbleOffset & 3);
					samp &= 0xf;
					samp |= tile.palette << 4;
					samp <<= 2;
					samp += sOffset;
				}
				else
				{
					samp >>= 8 - 4 * (int32)(nibbleOffset & 2);
					samp &= 0xff;
					samp <<= 2;
					samp += sOffset;
				}
				samp = (int32)Tmem16At(((uint32)samp | 0x400) ^ 1);
			}
		}
		return samp;
	}

	int32 SampleTextureCopy(ref RdpTile tile, int32 sIn, int32 tIn, int32 sOffset, bool tlut, int32 fbSize)
	{
		int32 s = ShiftCoord(sIn, (int32)tile.slo, tile.shiftS);
		int32 t = ShiftCoord(tIn, (int32)tile.tlo, tile.shiftT);
		s >>= 5;
		t >>= 5;

		int32 samp;
		if (fbSize == 0)
			samp = 0;
		else if (fbSize == 1)
		{
			samp = SampleTextureCopyWord(ref tile, s, t, sOffset >> 1, tlut);
			samp >>= 8 - 8 * (sOffset & 1);
			samp &= 0xff;
		}
		else
			samp = SampleTextureCopyWord(ref tile, s, t, sOffset, tlut);
		return samp;
	}

	[Inline] static void Bilinear3Tap2(int32 t00a, int32 t00b, int32 t10a, int32 t10b, int32 t01a, int32 t01b, int32 t11a, int32 t11b,
		int32 fracX, int32 fracY, out int32 oa, out int32 ob)
	{
		int32 sumFrac = fracX + fracY;
		bool up = sumFrac >= 32;
		int32 baseA = up ? t11a : t00a;
		int32 baseB = up ? t11b : t00b;
		int32 fx = up ? (32 - fracY) : fracX;
		int32 fy = up ? (32 - fracX) : fracY;
		int32 accA = (t10a - baseA) * fx + (t01a - baseA) * fy;
		int32 accB = (t10b - baseB) * fx + (t01b - baseB) * fy;
		accA += 0x10; accB += 0x10;
		accA >>= 5; accB >>= 5;
		oa = accA + baseA;
		ob = accB + baseB;
	}

	static RdpIv4 TextureConvertFactors(RdpIv4 texelIn, int32* factors)
	{
		int32 tr = RdpC.Sext(texelIn.x, 9);
		int32 tg = RdpC.Sext(texelIn.y, 9);
		int32 tb = RdpC.Sext(texelIn.z, 9);

		int32 r = tb + ((factors[0] * tg + 0x80) >> 8);
		int32 g = tb + ((factors[1] * tr + factors[2] * tg + 0x80) >> 8);
		int32 b = tb + ((factors[3] * tr + 0x80) >> 8);
		int32 a = tb;
		return .(r, g, b, a);
	}

	RdpIv4 SampleOne(ref RdpTile tile, int32 s, int32 t, bool tlut, uint32 lutOffset, uint32 addrXor, bool tlutType, uint32 chromaX)
	{
		if (tlut)
		{
			switch (tile.fmt)
			{
			case 0, 2, 3, 4:
				switch (tile.size)
				{
				case 0: return TexelCi4Tlut(ref tile, s, t, (uint32)tile.palette, lutOffset, addrXor, tlutType);
				case 1: return TexelCi8Tlut(ref tile, s, t, lutOffset, addrXor, tlutType);
				default: return TexelCi32Tlut(ref tile, s, t, lutOffset, addrXor, tlutType);
				}
			default: return .();
			}
		}

		switch (tile.fmt)
		{
		case 0: // RGBA
			switch (tile.size)
			{
			case 0: return TexelRgba4(ref tile, s, t);
			case 1: return TexelRgba8(ref tile, s, t);
			case 2: return TexelRgba16(ref tile, s, t);
			default: return TexelRgba32(ref tile, s, t);
			}
		case 1: return TexelYuv16(ref tile, s, t, chromaX);
		case 2: // CI
			switch (tile.size)
			{
			case 0: return TexelCi4(ref tile, s, t, (uint32)tile.palette);
			case 1: return TexelRgba8(ref tile, s, t);
			default: return TexelCi32(ref tile, s, t);
			}
		case 3: // IA
			switch (tile.size)
			{
			case 0: return TexelIa4(ref tile, s, t);
			case 1: return TexelIa8(ref tile, s, t);
			case 2: return TexelIa16(ref tile, s, t);
			default: return TexelCi32(ref tile, s, t);
			}
		case 4: // I
			switch (tile.size)
			{
			case 0: return TexelRgba4(ref tile, s, t);
			case 1: return TexelRgba8(ref tile, s, t);
			default: return TexelCi32(ref tile, s, t);
			}
		default: return .();
		}
	}

	RdpIv4 SampleTexture(ref RdpTile tile, int32 sIn, int32 tIn, bool tlut, bool tlutType, bool sampleQuad, bool midTexelState,
		bool convertOne, bool bilerp, int32* convFactors, RdpIv4 prevCycle)
	{
		int32 st_s = ClampAndShiftCoord((tile.flags & RdpC.TileClampS) != 0, sIn, (int32)tile.slo, (int32)tile.shi, tile.shiftS);
		int32 st_t = ClampAndShiftCoord((tile.flags & RdpC.TileClampT) != 0, tIn, (int32)tile.tlo, (int32)tile.thi, tile.shiftT);

		if (!tlut && !sampleQuad && !convertOne && tile.fmt != 1 && !sReference)
		{
			// point sampling: frac = 0, only the base texel is fetched (same result as the general path below)
			int32 ps = TexelMaskS(ref tile, st_s >> 5);
			int32 pt = TexelMaskT(ref tile, st_t >> 5) & 0xff;
			RdpIv4 texel = SampleOne(ref tile, ps, pt, false, 0, 0, false, 0);
			if (!bilerp)
				texel = TextureConvertFactors(texel, convFactors);
			return texel;
		}

		int32 fracX = 0, fracY = 0;
		if (sampleQuad || tlut)
		{
			fracX = st_s & 31;
			fracY = st_t & 31;
		}

		int32 sumFrac = fracX + fracY;
		st_s >>= 5;
		st_t >>= 5;

		int32 s0 = TexelMaskS(ref tile, st_s);
		int32 t0 = TexelMaskT(ref tile, st_t);
		int32 s1 = TexelMaskS(ref tile, st_s + 1);
		int32 t1 = TexelMaskT(ref tile, st_t + 1);

		// Very specific weird logic going on with t0 and t1.
		int32 tdiff = RdpC.Max(t1 - t0, -255);
		t1 = (t0 & 0xff) + tdiff;
		t0 &= 0xff;

		RdpIv4 tBase = .(), t10 = .(), t01 = .(), t11 = .();
		bool midTexel = midTexelState && bilerp && fracX == 0x10 && fracY == 0x10;

		bool upperLut = sumFrac >= 0x20;
		if (midTexel)
		{
			// Ensure we sample all 4 texels.
			sumFrac = 0;
		}

		bool yuv = tile.fmt == 1;
		int32 baseS, baseT;
		if (sumFrac >= 0x20) { baseS = s1; baseT = t1; } else { baseS = s0; baseT = t0; }
		int32 chromaFrac = ((s0 & 1) << 4) | (fracX >> 1);

		if (tlut)
		{
			if (!sampleQuad)
			{
				// Weird mode where we sample a bilinear footprint with the 4 banks of TLUT instead.
				baseS = s0; baseT = t0;
				s1 = s0;
				t1 = t0;
			}

			bool upper = sumFrac >= 0x20;
			uint32 addrXor = upperLut ? 2 : 1;
			tBase = SampleOne(ref tile, baseS, baseT, true, upper ? 3 : 0, addrXor, tlutType, 0);
			if (bilerp && (sReference || fracX != 0 || fracY != 0 || (convertOne && sampleQuad))) // with frac 0 the weights are 0: t10 and t01 do not contribute
			{
				t10 = SampleOne(ref tile, s1, t0, true, 1, addrXor, tlutType, 0);
				t01 = SampleOne(ref tile, s0, t1, true, 2, addrXor, tlutType, 0);
			}
			if (midTexel)
				t11 = SampleOne(ref tile, s1, t1, true, 3, addrXor, tlutType, 0);
		}
		else if (yuv)
		{
			uint32 chromaX0 = (uint32)s0 >> 1;
			uint32 chromaX1 = (uint32)(s1 + (s1 - s0)) >> 1;
			tBase = SampleOne(ref tile, s0, t0, false, 0, 0, false, chromaX0);
			if (sampleQuad)
			{
				t10 = SampleOne(ref tile, s1, t0, false, 0, 0, false, chromaX1);
				t01 = SampleOne(ref tile, s0, t1, false, 0, 0, false, chromaX0);
				t11 = SampleOne(ref tile, s1, t1, false, 0, 0, false, chromaX1);
			}
		}
		else
		{
			tBase = SampleOne(ref tile, baseS, baseT, false, 0, 0, false, 0);
			if (sampleQuad && (sReference || convertOne || (bilerp && (fracX | fracY) != 0)))
			{
				t10 = SampleOne(ref tile, s1, t0, false, 0, 0, false, 0);
				t01 = SampleOne(ref tile, s0, t1, false, 0, 0, false, 0);
			}
			if (midTexel)
				t11 = SampleOne(ref tile, s1, t1, false, 0, 0, false, 0);
		}

		RdpIv4 accum;

		if (convertOne)
		{
			// bilerp + convert_one path. !bilerp + convert_one path is trivial and is handled outside.
			int32 prevR = RdpC.Sext(prevCycle.x, 9);
			int32 prevG = RdpC.Sext(prevCycle.y, 9);
			int32 prevB = RdpC.Sext(prevCycle.z, 9);
			if (sampleQuad)
			{
				bool midRg = yuv ? (midTexelState && chromaFrac == 0x10 && fracY == 0x10) : midTexel;
				bool midBa = midTexel;

				bool upperBa = sumFrac >= 32;
				bool upperRg = yuv ? ((chromaFrac + fracY) >= 32 && !midRg) : upperBa;

				// prev_sext.gr / prev_sext.rg
				int32 frgX = upperRg ? prevG : prevR;
				int32 frgY = upperRg ? prevR : prevG;
				int32 fbaX = upperBa ? prevG : prevR;
				int32 fbaY = upperBa ? prevR : prevG;

				int32 cr, cg, cb, ca;
				if (midRg)
				{
					cr = frgX * (t01.x - t11.x) + frgY * (t10.x - t11.x) + ((tBase.x - t11.x) << 6) + 0x80;
					cg = frgX * (t01.y - t11.y) + frgY * (t10.y - t11.y) + ((tBase.y - t11.y) << 6) + 0x80;
				}
				else
				{
					int32 bx = (upperRg && yuv) ? t11.x : tBase.x;
					int32 by = (upperRg && yuv) ? t11.y : tBase.y;
					cr = frgX * (t10.x - bx) + frgY * (t01.x - bx) + 0x80;
					cg = frgX * (t10.y - by) + frgY * (t01.y - by) + 0x80;
				}

				if (midBa)
				{
					cb = fbaX * (t01.z - t11.z) + fbaY * (t10.z - t11.z) + ((tBase.z - t11.z) << 6) + 0x80;
					ca = fbaX * (t01.w - t11.w) + fbaY * (t10.w - t11.w) + ((tBase.w - t11.w) << 6) + 0x80;
				}
				else
				{
					int32 bz = (upperBa && yuv) ? t11.z : tBase.z;
					int32 bw = (upperBa && yuv) ? t11.w : tBase.w;
					cb = fbaX * (t10.z - bz) + fbaY * (t01.z - bz) + 0x80;
					ca = fbaX * (t10.w - bw) + fbaY * (t01.w - bw) + 0x80;
				}

				accum = .((cr >> 8) + prevB, (cg >> 8) + prevB, (cb >> 8) + prevB, (ca >> 8) + prevB);
			}
			else
				accum = .(prevB, prevB, prevB, prevB);
		}
		else if (yuv)
		{
			if (sampleQuad)
			{
				int32 chromaX, chromaY, lumaZ, lumaW;
				if (bilerp)
				{
					bool midChroma = midTexelState && chromaFrac == 0x10 && fracY == 0x10;
					if (midChroma)
					{
						chromaX = (tBase.x + t10.x + t11.x + t01.x + 2) >> 2;
						chromaY = (tBase.y + t10.y + t11.y + t01.y + 2) >> 2;
					}
					else
						Bilinear3Tap2(tBase.x, tBase.y, t10.x, t10.y, t01.x, t01.y, t11.x, t11.y, chromaFrac, fracY, out chromaX, out chromaY);

					if (midTexel)
					{
						lumaZ = (tBase.z + t10.z + t11.z + t01.z + 2) >> 2;
						lumaW = (tBase.w + t10.w + t11.w + t01.w + 2) >> 2;
					}
					else
						Bilinear3Tap2(tBase.z, tBase.w, t10.z, t10.w, t01.z, t01.w, t11.z, t11.w, fracX, fracY, out lumaZ, out lumaW);
				}
				else
				{
					// Weird path. Seems to pick either t00 or t11 for purposes of nearest.
					if (fracX + fracY >= 32) { lumaZ = t11.z; lumaW = t11.w; } else { lumaZ = tBase.z; lumaW = tBase.w; }
					if (chromaFrac + fracY >= 32) { chromaX = t11.x; chromaY = t11.y; } else { chromaX = tBase.x; chromaY = tBase.y; }
				}
				accum = .(chromaX, chromaY, lumaZ, lumaW);
			}
			else
				accum = tBase;
		}
		else if (midTexel)
		{
			accum = .((tBase.x + t01.x + t10.x + t11.x + 2) >> 2, (tBase.y + t01.y + t10.y + t11.y + 2) >> 2,
				(tBase.z + t01.z + t10.z + t11.z + 2) >> 2, (tBase.w + t01.w + t10.w + t11.w + 2) >> 2);
		}
		else if (bilerp && (sampleQuad || tlut))
		{
			bool up = sumFrac >= 32;
			int32 fx = up ? (32 - fracY) : fracX;
			int32 fy = up ? (32 - fracX) : fracY;
			accum = .(
				(((t10.x - tBase.x) * fx + (t01.x - tBase.x) * fy + 0x10) >> 5) + tBase.x,
				(((t10.y - tBase.y) * fx + (t01.y - tBase.y) * fy + 0x10) >> 5) + tBase.y,
				(((t10.z - tBase.z) * fx + (t01.z - tBase.z) * fy + 0x10) >> 5) + tBase.z,
				(((t10.w - tBase.w) * fx + (t01.w - tBase.w) * fy + 0x10) >> 5) + tBase.w);
		}
		else
			accum = tBase;

		// If we don't spend math on bilerp for this cycle, we get conversion instead.
		if (!bilerp && !convertOne)
			accum = TextureConvertFactors(accum, convFactors);

		return accum;
	}

	void ComputeLod2Cycle(ref int32 tile0, ref int32 tile1, out int32 lodFrac, int32 maxLevel, int32 minLod,
		int32 sA, int32 tA, int32 sDx, int32 tDx, int32 sDy, int32 tDy,
		bool perspectiveOverflow, bool texLodEn, bool sharpenTexEn, bool detailTexEn)
	{
		bool magnify = false;
		bool distant = false;
		int32 tileOffset = 0;
		lodFrac = 0;

		if (perspectiveOverflow)
		{
			distant = true;
			lodFrac = 0xff;
		}
		else
		{
			int32 dxx = sDx - sA;
			int32 dxy = tDx - tA;
			// Kinda abs, except it's 1 less than expected if negative.
			dxx ^= dxx >> 31;
			dxy ^= dxy >> 31;
			int32 dyx = sDy - sA;
			int32 dyy = tDy - tA;
			dyx ^= dyx >> 31;
			dyy ^= dyy >> 31;

			int32 maxDx = RdpC.Max(dxx, dyx);
			int32 maxDy = RdpC.Max(dxy, dyy);
			int32 maxD = RdpC.Max(maxDx, maxDy);

			if (maxD >= 0x4000)
			{
				distant = true;
				lodFrac = 0xff;
				tileOffset = maxLevel;
			}
			else if (maxD < 32) // LOD < 0
			{
				distant = maxLevel == 0;
				magnify = true;

				if (!sharpenTexEn && !detailTexEn)
					lodFrac = distant ? 0xff : 0;
				else
					lodFrac = (RdpC.Max(minLod, maxD) << 3) + (sharpenTexEn ? -0x100 : 0);
			}
			else
			{
				int32 mipBase = RdpC.Max(RdpC.FindMsb(maxD >> 5), 0);
				distant = mipBase >= maxLevel;

				if (distant && !sharpenTexEn && !detailTexEn)
				{
					lodFrac = 0xff;
				}
				else
				{
					lodFrac = ((maxD << 3) >> mipBase) & 0xff;
					tileOffset = mipBase;
				}
			}
		}

		if (texLodEn)
		{
			if (distant)
				tileOffset = maxLevel;

			if (!detailTexEn)
			{
				tile0 = (tile0 + tileOffset) & 7;
				if (distant || (!sharpenTexEn && magnify))
					tile1 = tile0;
				else
					tile1 = (tile0 + 1) & 7;
			}
			else
			{
				tile1 = (tile0 + tileOffset + ((distant || magnify) ? 1 : 2)) & 7;
				tile0 = (tile0 + tileOffset + (magnify ? 0 : 1)) & 7;
			}
		}
	}
}
