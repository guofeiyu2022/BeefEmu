// Framebuffer access, depth test, blender, coverage and write-back.
// Derived from ParaLLEl-RDP (MIT license, Copyright (c) 2020 Themaister): shaders/memory_interfacing.h, depth_test.h,
// blender.h, coverage.h, z_encode.h. See ../../LICENSE-parallel-rdp.txt.
using System;

namespace BeefEmu.N64;

extension RdpRenderer
{
	// ---- memory_interfacing.h ----
	void LoadVramColor(uint32 index)
	{
		let pix = mPix;
		switch (mFbFmt)
		{
		case RdpC.FbI4, RdpC.FbI8:
			{
				int32 word = (int32)Vram8(index);
				pix.cur = .(word, word, word, (int32)mHidden[(index >> 1) & mRamMask16]);
			}
		case RdpC.Fb5551:
			{
				uint32 word = Vram16(index);
				int32 r = (int32)(word >> 8) & 0xf8;
				int32 g = (int32)(word >> 3) & 0xf8;
				int32 b = (int32)(word << 2) & 0xf8;
				int32 a = ((int32)mHidden[index & mRamMask16] << 5) | ((int32)(word & 1) << 7);
				pix.cur = .(r, g, b, a);
			}
		case RdpC.FbIa88:
			{
				uint32 word = Vram16(index);
				int32 i = (int32)(word >> 8);
				pix.cur = .(i, i, i, (int32)(word & 0xff));
			}
		default:
			{
				uint32 word = Vram32(index);
				pix.cur = .((int32)(word >> 24), (int32)((word >> 16) & 0xff), (int32)((word >> 8) & 0xff), (int32)(word & 0xff));
			}
		}
	}

	void LoadVramDepth(uint32 index)
	{
		let pix = mPix;
		uint32 word = Vram16(index);
		pix.curDepth = (int32)(word >> 2);
		pix.curDz = (int32)mHidden[index & mRamMask16] | (int32)((word & 3) << 2);
	}

	void AliasColorToDepth()
	{
		let pix = mPix;
		switch (mFbFmt)
		{
		case RdpC.Fb5551:
			{
				pix.curDz = (pix.cur.w >> 3) | (pix.cur.z & 8);
				int32 word = (pix.cur.x & 0xf8) << 6;
				word |= (pix.cur.y & 0xf8) << 1;
				word |= (pix.cur.z & 0xf8) >> 4;
				pix.curDepth = word;
			}
		case RdpC.FbIa88:
			{
				int32 word = (pix.cur.x << 8) | pix.cur.w;
				int32 hiddenWord = (word & 1) * 3;
				pix.curDepth = word >> 2;
				pix.curDz = ((word & 3) << 2) | hiddenWord;
			}
		default:
		}
	}

	void AliasDepthToColor()
	{
		let pix = mPix;
		int32 word = (pix.curDepth << 4) | pix.curDz;
		switch (mFbFmt)
		{
		case RdpC.Fb5551:
			pix.cur.x = (word >> 10) & 0xf8;
			pix.cur.y = (word >> 5) & 0xf8;
			pix.cur.z = (word >> 0) & 0xf8;
			pix.cur.w = (word & 7) << 5;
		case RdpC.FbIa88:
			pix.cur.x = (word >> 10) & 0xff;
			pix.cur.w = (word >> 2) & 0xff;
		default:
		}
		pix.colorDirty = true;
	}

	void StoreVramColor(uint32 index)
	{
		let pix = mPix;
		if (!pix.colorDirty) return;
		switch (mFbFmt)
		{
		case RdpC.FbI4:
			SetVram8(index, 0);
			if ((index & 1) != 0)
				mHidden[(index >> 1) & mRamMask16] = (uint8)pix.cur.w;
		case RdpC.FbI8:
			{
				int32 col = (index & 1) != 0 ? pix.cur.y : pix.cur.x;
				SetVram8(index, (uint32)col);
				if ((index & 1) != 0)
					mHidden[(index >> 1) & mRamMask16] = (uint8)((col & 1) * 3);
			}
		case RdpC.Fb5551:
			{
				int32 r = pix.cur.x & 0xf8, g = pix.cur.y & 0xf8, b = pix.cur.z & 0xf8;
				int32 cov = (int32)((uint32)pix.cur.w >> 5);
				int32 word = (r << 8) | (g << 3) | (b >> 2) | (cov >> 2);
				SetVram16(index, (uint32)word);
				mHidden[index & mRamMask16] = (uint8)(cov & 3);
			}
		case RdpC.FbIa88:
			{
				int32 word = (pix.cur.x << 8) | pix.cur.w;
				SetVram16(index, (uint32)word);
				mHidden[index & mRamMask16] = (uint8)((pix.cur.w & 1) * 3);
			}
		default:
			{
				uint32 word = ((uint32)pix.cur.x << 24) | ((uint32)pix.cur.y << 16) | ((uint32)pix.cur.z << 8) | (uint32)pix.cur.w;
				SetVram32(index, word);
				mHidden[(2 * index) & mRamMask16] = (uint8)((pix.cur.y & 1) * 3);
				mHidden[(2 * index + 1) & mRamMask16] = (uint8)((pix.cur.w & 1) * 3);
			}
		}
	}

	void StoreVramDepth(uint32 index)
	{
		let pix = mPix;
		if (!mFbAlias)
		{
			if (pix.depthDirty)
			{
				SetVram16(index, (uint32)((pix.curDepth << 2) | (pix.curDz >> 2)));
				mHidden[index & mRamMask16] = (uint8)(pix.curDz & 3);
			}
		}
	}

	void WriteColor(RdpIv4 col)
	{
		let pix = mPix;
		if (mFbFmt == RdpC.FbI4)
		{
			pix.cur.x = col.x; pix.cur.y = col.y; pix.cur.z = col.z;
		}
		else
			pix.cur = col;
		pix.colorDirty = true;
	}

	RdpIv4 DecodeMemoryColor(bool imageReadEn)
	{
		let pix = mPix;
		int32 memoryCoverage = imageReadEn ? (pix.cur.w & 0xe0) : 0xe0;
		int32 r, g, b;
		switch (mFbFmt)
		{
		case RdpC.FbI4:
			r = 0; g = 0; b = 0;
			memoryCoverage = 0xe0;
		case RdpC.FbI8:
			r = pix.cur.x; g = r; b = r;
			memoryCoverage = 0xe0;
		case RdpC.Fb5551:
			r = pix.cur.x & 0xf8; g = pix.cur.y & 0xf8; b = pix.cur.z & 0xf8;
		case RdpC.FbIa88:
			r = pix.cur.x; g = r; b = r;
		default:
			r = pix.cur.x; g = pix.cur.y; b = pix.cur.z;
		}
		return .(r, g, b, memoryCoverage);
	}

	void CopyPipeline(int32 wordIn)
	{
		int32 word = wordIn;
		switch (mFbFmt)
		{
		case RdpC.FbI4:
			mPix.cur = .(0, 0, 0, 0);
			mPix.colorDirty = true;
		case RdpC.FbI8:
			word &= 0xff;
			WriteColor(.(word, word, word, word));
		case RdpC.Fb5551:
			{
				int32 r = (word >> 8) & 0xf8;
				int32 g = (word >> 3) & 0xf8;
				int32 b = (word << 2) & 0xf8;
				int32 a = (word & 1) * 0xe0;
				WriteColor(.(r, g, b, a));
			}
		default:
		}

		if (mFbAlias)
			AliasColorToDepth();
	}

	void FillColor(uint32 colIn)
	{
		uint32 col = colIn;
		switch (mFbFmt)
		{
		case RdpC.Fb8888:
			WriteColor(.((int32)((col >> 24) & 0xff), (int32)((col >> 16) & 0xff), (int32)((col >> 8) & 0xff), (int32)(col & 0xff)));
		case RdpC.Fb5551:
			{
				col >>= ((mPix.colorFbIndex & 1) ^ 1) * 16;
				int32 r = (int32)(col >> 8) & 0xf8;
				int32 g = (int32)(col >> 3) & 0xf8;
				int32 b = (int32)(col << 2) & 0xf8;
				int32 a = (int32)(col & 1) * 0xe0;
				WriteColor(.(r, g, b, a));
			}
		case RdpC.FbIa88:
			{
				col >>= ((mPix.colorFbIndex & 1) ^ 1) * 16;
				col &= 0xffff;
				int32 r = (int32)(col >> 8) & 0xff;
				int32 a = (int32)(col & 0xff);
				WriteColor(.(r, r, r, a));
			}
		case RdpC.FbI8:
			{
				col >>= ((mPix.colorFbIndex & 3) ^ 3) * 8;
				col &= 0xff;
				WriteColor(.((int32)col, (int32)col, (int32)col, (int32)col));
			}
		default:
		}

		if (mFbAlias)
			AliasColorToDepth();
	}

	// ---- coverage.h ----
	static int32 BlendCoverage(int32 coverage, int32 memoryCoverage, bool blendEn, int32 mode)
	{
		switch (mode)
		{
		case 0: // clamp
			if (blendEn)
				return RdpC.Min(7, memoryCoverage + coverage);
			else
				return (coverage - 1) & 7;
		case 1: return (coverage + memoryCoverage) & 7;
		case 2: return 7;
		default: return memoryCoverage;
		}
	}

	// ---- dither.h ----
	static void RgbDither(ref int32 r, ref int32 g, ref int32 b, int32 dith)
	{
		int32 origR = r, origG = g, origB = b;
		r = DitherChannel(origR, (dith >> 0) & 7);
		g = DitherChannel(origG, (dith >> 3) & 7);
		b = DitherChannel(origB, (dith >> 6) & 7);
	}

	[Inline] static int32 DitherChannel(int32 orig, int32 rgbDith)
	{
		int32 rgb = orig > 247 ? 255 : (orig & 0xf8) + 8;
		int32 replaceSign = (rgbDith - (orig & 7)) >> 31;
		int32 ditherDiff = rgb - orig;
		rgb = orig + (ditherDiff & replaceSign);
		return rgb & 0xff;
	}

	// ---- depth_test.h ----
	static bool DepthTest(int32 z, int32 dz, int32 dzCompressed, int32 currentDepth, int32 currentDz,
		ref int32 coverageCount, int32 currentCoverageCount, bool zCompare, int32 zMode,
		bool forceBlend, bool aaEnable, out bool blendEn, out bool coverageWrap, out int32 blendShiftX, out int32 blendShiftY)
	{
		bool depthPass;

		if (zCompare)
		{
			int32 memoryZ = RdpC.ZDecompress(currentDepth);
			int32 memoryDz = RdpC.DzDecompress(currentDz);
			int32 precisionFactor = (currentDepth >> 11) & 0xf;
			bool coplanar = false;

			blendShiftX = RdpC.Clamp(dzCompressed - currentDz, 0, 4);
			blendShiftY = RdpC.Clamp(currentDz - dzCompressed, 0, 4);

			if (precisionFactor < 3)
			{
				if (memoryDz != 0x8000)
					memoryDz = RdpC.Max(memoryDz << 1, 16 >> precisionFactor);
				else
				{
					coplanar = true;
					memoryDz = 0xffff;
				}
			}

			int32 combinedDz = dz | memoryDz;
			// combine_dz: find largest POT which is <= dz.
			if (combinedDz != 0)
				combinedDz = 1 << RdpC.FindMsb(combinedDz);
			int32 combinedDzInterpenetrate = combinedDz;
			combinedDz <<= 3;

			bool farther = coplanar || ((z + combinedDz) >= memoryZ);
			bool overflow = (coverageCount + currentCoverageCount) >= 8;

			blendEn = forceBlend || (!overflow && aaEnable && farther);
			coverageWrap = overflow;

			depthPass = false;
			bool maxZ = memoryZ == 0x3ffff;
			bool front = z < memoryZ;
			int32 zClosestPossible = z - combinedDz;
			bool nearer = coplanar || (zClosestPossible <= memoryZ);

			switch (zMode)
			{
			case 0: // opaque
				depthPass = maxZ || (overflow ? front : nearer);
			case 1: // interpenetrating
				if (!front || !farther || !overflow)
				{
					depthPass = maxZ || (overflow ? front : nearer);
				}
				else
				{
					combinedDzInterpenetrate = RdpC.DzCompressGpu(combinedDzInterpenetrate & 0xffff);
					int32 cvgCoeff = ((memoryZ >> combinedDzInterpenetrate) - (z >> combinedDzInterpenetrate)) & 0xf;
					coverageCount = RdpC.Min((cvgCoeff * coverageCount) >> 3, 8);
					depthPass = true;
				}
			case 2: // transparent
				depthPass = front || maxZ;
			default: // decal
				depthPass = farther && nearer && !maxZ;
			}
		}
		else
		{
			blendShiftX = 0;
			blendShiftY = RdpC.Min(0xf - dzCompressed, 4);

			bool overflow = (coverageCount + currentCoverageCount) >= 8;
			blendEn = forceBlend || (!overflow && aaEnable);
			coverageWrap = overflow;
			depthPass = true;
		}
		return depthPass;
	}

	// ---- blender.h ----
	// pixel: color RGBA (alpha is pixel alpha); memory: RGBA; returns rgb in r,g,b
	void Blender(RdpIv4 pixelColor, RdpIv4 memoryColor, int32* fog, int32* blendColor, int32 shadeAlpha, int32* modes,
		bool forceBlend, bool blendEn, bool colorOnCoverage, bool coverageWrap, int32 shiftX, int32 shiftY, bool finalCycle,
		out int32 oR, out int32 oG, out int32 oB)
	{
		int32 r1, g1, b1;
		switch (modes[2])
		{
		case 0: r1 = pixelColor.x; g1 = pixelColor.y; b1 = pixelColor.z;
		case 1: r1 = memoryColor.x; g1 = memoryColor.y; b1 = memoryColor.z;
		case 2: r1 = blendColor[0]; g1 = blendColor[1]; b1 = blendColor[2];
		default: r1 = fog[0]; g1 = fog[1]; b1 = fog[2];
		}

		if (finalCycle)
		{
			if (colorOnCoverage && !coverageWrap)
			{
				oR = r1; oG = g1; oB = b1;
				return;
			}
		}

		int32 r0, g0, b0;
		switch (modes[0])
		{
		case 0: r0 = pixelColor.x; g0 = pixelColor.y; b0 = pixelColor.z;
		case 1: r0 = memoryColor.x; g0 = memoryColor.y; b0 = memoryColor.z;
		case 2: r0 = blendColor[0]; g0 = blendColor[1]; b0 = blendColor[2];
		default: r0 = fog[0]; g0 = fog[1]; b0 = fog[2];
		}

		if (finalCycle)
		{
			if (!blendEn || (modes[1] == 0 && modes[3] == 0 && pixelColor.w == 0xff))
			{
				oR = r0; oG = g0; oB = b0;
				return;
			}
		}

		int32 a0, a1;
		switch (modes[1])
		{
		case 0: a0 = pixelColor.w;
		case 1: a0 = fog[3];
		case 2: a0 = shadeAlpha;
		default: a0 = 0;
		}

		switch (modes[3])
		{
		case 0: a1 = ~a0 & 0xff;
		case 1: a1 = memoryColor.w;
		case 2: a1 = 0xff;
		default: a1 = 0;
		}

		a0 >>= 3;
		a1 >>= 3;

		if (modes[3] == 1)
		{
			a0 = (a0 >> shiftX) & 0x3c;
			a1 = (a1 >> shiftY) | 3;
		}

		int32 bR = r0 * a0 + r1 * (a1 + 1);
		int32 bG = g0 * a0 + g1 * (a1 + 1);
		int32 bB = b0 * a0 + b1 * (a1 + 1);

		if (!finalCycle || forceBlend)
		{
			oR = (bR >> 5) & 0xff;
			oG = (bG >> 5) & 0xff;
			oB = (bB >> 5) & 0xff;
		}
		else
		{
			// Serious funk here. Somehow the RDP implemented a divider to deal with weighted average.
			int32 blendSum = (a0 >> 2) + (a1 >> 2) + 1;
			bR = (bR >> 2) & 0x7ff;
			bG = (bG >> 2) & 0x7ff;
			bB = (bB >> 2) & 0x7ff;
			oR = LutBlend((blendSum << 11) | bR);
			oG = LutBlend((blendSum << 11) | bG);
			oB = LutBlend((blendSum << 11) | bB);
		}
	}

	[Inline] static int32 LutBlend(int32 index)
	{
		// texelFetch out of range returns 0 with robust buffer access
		if ((uint32)index >= 0x8000) return 0;
		return (int32)RdpLutData.BlenderLut[index];
	}

	// ---- memory_interfacing.h: depth_blend ----
	void DepthBlend(RdpPrim* p)
	{
		let pix = mPix;
		int32 z = pix.zDith >> 9;
		int32 dith = pix.zDith & 0x1ff;
		int32 coverageCount = pix.coverageCount;
		RdpIv4 combined = pix.combined;
		int32 shadeAlpha = pix.shadeAlpha;

		RdpDerived* derived = &p.derived;
		int32 dbFlags = p.dbFlags;

		bool forceBlend = (dbFlags & RdpC.DbForceBlend) != 0;
		bool zCompare = (dbFlags & RdpC.DbDepthTest) != 0;
		bool zUpdate = (dbFlags & RdpC.DbDepthUpdate) != 0;
		bool imageReadEnable = (dbFlags & RdpC.DbImageRead) != 0;
		bool colorOnCoverage = (dbFlags & RdpC.DbColorOnCoverage) != 0;
		bool blendMulticycle = (dbFlags & RdpC.DbMultiCycle) != 0;
		bool aaEnable = (dbFlags & RdpC.DbAa) != 0;
		bool ditherEn = (dbFlags & RdpC.DbDitherEnable) != 0;

		bool blendEn, coverageWrap;
		int32 shiftX, shiftY;

		RdpIv4 memoryColor = DecodeMemoryColor(imageReadEnable);
		int32 memoryCoverage = memoryColor.w >> 5;

		bool zPass = DepthTest(z, derived.dz, derived.dzCompressed, pix.curDepth, pix.curDz, ref coverageCount, memoryCoverage,
			zCompare, p.zMode, forceBlend, aaEnable, out blendEn, out coverageWrap, out shiftX, out shiftY);

		// Pixel tests.
		if (zPass && (!aaEnable || coverageCount != 0))
		{
			RdpIv4 pixelColor = combined;
			int32* modes = &p.blend0[0];
			int32 r, g, b;
			if (blendMulticycle)
			{
				Blender(pixelColor, memoryColor, &derived.fog[0], &derived.blend[0], shadeAlpha, modes,
					forceBlend, blendEn, colorOnCoverage, coverageWrap, shiftX, shiftY, false, out r, out g, out b);
				pixelColor.x = r; pixelColor.y = g; pixelColor.z = b;
				modes = &p.blend1[0];
			}
			Blender(pixelColor, memoryColor, &derived.fog[0], &derived.blend[0], shadeAlpha, modes,
				forceBlend, blendEn, colorOnCoverage, coverageWrap, shiftX, shiftY, true, out r, out g, out b);

			// Dither
			if (ditherEn)
				RgbDither(ref r, ref g, ref b, dith);

			// Coverage blending
			int32 newCoverage = BlendCoverage(coverageCount, memoryCoverage, blendEn, p.coverageMode);

			// Writeback
			WriteColor(.(r, g, b, newCoverage << 5));

			// Z-writeback.
			if (zUpdate)
			{
				pix.curDepth = RdpC.ZCompress(z);
				pix.curDz = derived.dzCompressed;
				pix.depthDirty = true;

				if (mFbAlias)
					AliasDepthToColor();
			}
			else if (mFbAlias)
				AliasColorToDepth();
		}
	}
}
