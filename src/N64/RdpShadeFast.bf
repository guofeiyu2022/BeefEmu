// Optimized per-pixel shading with the same results as ShadePixelRef (RdpShade.bf, a direct port of ParaLLEl-RDP's
// shading.h / combiner.h). Derived from ParaLLEl-RDP (MIT license, Copyright (c) 2020 Themaister); see
// ../../LICENSE-parallel-rdp.txt.
//
// Differences from the reference path (all result-neutral, verified by RdpTest's differential test):
//  - the color combiner runs from per-primitive tables of source slots instead of decoding selectors per pixel
//  - unused attributes (shade, z, S/T) are not interpolated
//  - pixels fully inside the span skip the coverage computation
//  - point sampled textures take a short path
using System;

namespace BeefEmu.N64;

extension RdpRenderer
{
	public static bool sReference; // use the reference (slow) shading path

	// Combiner source slots (RdpPixelState.v):
	//  0..3 combined, 4..7 texel0, 8..11 texel1, 12..15 shade, 16 noise, 17 lod fraction, 18 one (0x100), 19 zero,
	//  20..35 cycle 0 constants (muladd, mulsub, mul, add: r, g, b, a), 36..51 cycle 1 constants, 52..55 K4/K5 of cycles 0/1
	static void BuildSelectors(int32 cycle, int32* rgb, int32* alpha, uint8* sel)
	{
		int32 constBase = 20 + cycle * 16;
		int32 k4Slot = 52 + cycle * 2;
		int32 k5Slot = 53 + cycle * 2;

		for (int32 g < 4)
		{
			for (int32 c < 4)
			{
				bool isAlpha = c == 3;
				int32 s = isAlpha ? alpha[g] : rgb[g];
				int32 idx = 19;
				switch (g)
				{
				case 0: // muladd
					if (!isAlpha)
					{
						switch (s)
						{
						case 0: idx = c;
						case 1: idx = 4 + c;
						case 2: idx = 8 + c;
						case 4: idx = 12 + c;
						case 7: idx = 16;
						case 6: idx = 18;
						default: idx = constBase + c;
						}
					}
					else
					{
						switch (s)
						{
						case 0: idx = 3;
						case 1: idx = 7;
						case 2: idx = 11;
						case 4: idx = 15;
						case 6: idx = 18;
						default: idx = constBase + 3;
						}
					}
				case 1: // mulsub
					if (!isAlpha)
					{
						switch (s)
						{
						case 0: idx = c;
						case 1: idx = 4 + c;
						case 2: idx = 8 + c;
						case 4: idx = 12 + c;
						case 7: idx = k4Slot;
						default: idx = constBase + 4 + c;
						}
					}
					else
					{
						switch (s)
						{
						case 0: idx = 3;
						case 1: idx = 7;
						case 2: idx = 11;
						case 4: idx = 15;
						case 6: idx = 18;
						default: idx = constBase + 4 + 3;
						}
					}
				case 2: // mul
					if (!isAlpha)
					{
						switch (s)
						{
						case 0: idx = c;
						case 7: idx = 3;
						case 1: idx = 4 + c;
						case 2: idx = 8 + c;
						case 4: idx = 12 + c;
						case 8: idx = 7;
						case 9: idx = 11;
						case 11: idx = 15;
						case 13: idx = 17;
						case 15: idx = k5Slot;
						default: idx = constBase + 8 + c;
						}
					}
					else
					{
						switch (s)
						{
						case 0: idx = 17;
						case 1: idx = 7;
						case 2: idx = 11;
						case 4: idx = 15;
						default: idx = constBase + 8 + 3;
						}
					}
				default: // add
					if (!isAlpha)
					{
						switch (s)
						{
						case 0: idx = c;
						case 1: idx = 4 + c;
						case 2: idx = 8 + c;
						case 4: idx = 12 + c;
						case 6: idx = 18;
						default: idx = constBase + 12 + c;
						}
					}
					else
					{
						switch (s)
						{
						case 0: idx = 3;
						case 1: idx = 7;
						case 2: idx = 11;
						case 4: idx = 15;
						case 6: idx = 18;
						default: idx = constBase + 12 + 3;
						}
					}
				}
				sel[g * 4 + c] = (uint8)idx;
			}
		}
	}

	// per-primitive part: selector tables, constants and "what is needed" flags
	void BuildCombinerTables(RdpPrim* p)
	{
		BuildSelectors(0, &p.combRgb0[0], &p.combAlpha0[0], &p.sel[0]);
		BuildSelectors(1, &p.combRgb1[0], &p.combAlpha1[0], &p.sel[16]);

		int32* v = &mPix.v[0];
		v[18] = 0x100;
		v[19] = 0;
		for (int32 cyc < 2)
		{
			int32 b = 20 + cyc * 16;
			for (int32 k < 4)
			{
				v[b + k] = p.derived.c[cyc].muladd[k];
				v[b + 4 + k] = p.derived.c[cyc].mulsub[k];
				v[b + 8 + k] = p.derived.c[cyc].mul[k];
				v[b + 12 + k] = p.derived.c[cyc].add[k];
			}
			v[52 + cyc * 2] = (p.derived.c[cyc].mulsub[1] << 8) | p.derived.c[cyc].mulsub[2];
			v[53 + cyc * 2] = (p.derived.c[cyc].mul[1] << 8) | p.derived.c[cyc].mul[2];
		}

		// needShade: any active combiner input reads the shade color, or the blender uses shade alpha
		bool multi = (p.staticFlags & RdpC.RMultiCycle) != 0;
		bool needShade = false;
		for (int32 i = multi ? 0 : 16; i < 32; i++)
			if (p.sel[i] >= 12 && p.sel[i] <= 15) needShade = true;
		if (p.blend0[1] == 2 || (multi && p.blend1[1] == 2)) needShade = true;
		p.needShade = needShade;

		int32 flags = p.staticFlags;
		p.needSt = (flags & (RdpC.RUsesTexel0 | RdpC.RUsesTexel1 | RdpC.RUsesPipelinedTexel1 | RdpC.RUsesLod)) != 0;
		p.needZ = (p.dbFlags & (RdpC.DbDepthTest | RdpC.DbDepthUpdate)) != 0;
	}

	// Copy-mode rasterization (same result as ShadePixelRef copy branch + CopyPipeline + the color store, without the
	// per-pixel framebuffer load/store state: copy mode replaces every color channel it writes). The depth buffer is not
	// touched in copy mode unless it aliases the color image (not handled here).
	void CopyRows(RdpPrim* p, int32 minActiveLine, int32 maxActiveLine, int32 height)
	{
		int32 flags = p.staticFlags;
		bool tlut = (flags & RdpC.RTlut) != 0;
		bool perspective = (flags & RdpC.RPerspective) != 0;
		bool alphaTest = (flags & RdpC.RAlphaTest) != 0;
		bool flip = (p.setup.flags & RdpC.TriFlip) != 0;
		int32 fbSize, dxMask, dxShift;
		CopyFbInfo(out fbSize, out dxMask, out dxShift);
		int32 tile0 = p.setup.tile & 7;
		int32 fbWidth = (int32)mFbWidth;

		for (int32 y = minActiveLine; y <= maxActiveLine; y++)
		{
			int32 row = y - minActiveLine;
			if (row >= height) break;
			RdpSpan* span = &mSpans[row];
			if (span.validLine == 0) continue;

			int32 x0 = RdpC.Max(span.startX, 0);
			int32 x1 = RdpC.Min(span.endX, fbWidth - 1);
			uint32 rowIndex = mFbAddrIndex + mFbWidth * (uint32)y;
			for (int32 x = x0; x <= x1; x++)
			{
				int32 s, t, sOffset;
				InterpolateStCopy(span, &p.attr.dstzwDx[0], x, perspective, flip, dxMask, dxShift, out s, out t, out sOffset);
				int32 w = SampleTextureCopy(ref p.tiles[tile0], s, t, sOffset, tlut, fbSize);
				if (alphaTest && fbSize == 2 && (w & 1) == 0)
					continue;
				mPixelsShaded++;

				uint32 index = rowIndex + (uint32)x;
				switch (mFbFmt)
				{
				case RdpC.Fb5551:
					// r/g/b keep their top 5 bits, alpha bit 0 becomes coverage 7 (hidden 3) or 0
					SetVram16(index, (uint32)w & 0xffff);
					mHidden[index & mRamMask16] = (uint8)((w & 1) * 3);
				case RdpC.FbI8:
					{
						int32 col = w & 0xff;
						SetVram8(index, (uint32)col);
						if ((index & 1) != 0)
							mHidden[(index >> 1) & mRamMask16] = (uint8)((col & 1) * 3);
					}
				case RdpC.FbI4:
					SetVram8(index, 0);
					if ((index & 1) != 0)
						mHidden[(index >> 1) & mRamMask16] = 0;
				default: // 32bpp / IA88: copy_pipeline writes nothing
				}
			}
		}
	}

	[Inline] static void RunCycle(int32* v, uint8* sel, out int32 r, out int32 g, out int32 b, out int32 a)
	{
		r = CombinerEquation(v[sel[0]], v[sel[4]], v[sel[8]], v[sel[12]]);
		g = CombinerEquation(v[sel[1]], v[sel[5]], v[sel[9]], v[sel[13]]);
		b = CombinerEquation(v[sel[2]], v[sel[6]], v[sel[10]], v[sel[14]]);
		a = CombinerEquation(v[sel[3]], v[sel[7]], v[sel[11]], v[sel[15]]);
	}

	bool ShadePixel(RdpPrim* p, RdpSpan* span, RdpSpan* nextSpan, int32 x, int32 y)
	{
		if (sReference)
			return ShadePixelRef(p, span, nextSpan, x, y);

		let pix = mPix;
		int32 flags = p.staticFlags;

		if ((flags & (RdpC.RCopy | RdpC.RFill)) != 0 || (flags & RdpC.RNeedNoise) != 0)
			return ShadePixelRef(p, span, nextSpan, x, y);

		bool tlut = (flags & RdpC.RTlut) != 0;
		bool tlutType = (flags & RdpC.RTlutType) != 0;
		bool sampleQuad = (flags & RdpC.RSampleQuad) != 0;
		bool cvgTimesAlpha = (flags & RdpC.RCvgTimesAlpha) != 0;
		bool alphaCvgSelect = (flags & RdpC.RAlphaCvgSelect) != 0;
		bool perspective = (flags & RdpC.RPerspective) != 0;
		bool aaEnable = (flags & RdpC.RAa) != 0;
		bool multiCycle = (flags & RdpC.RMultiCycle) != 0;
		bool alphaTest = (flags & RdpC.RAlphaTest) != 0;
		bool midTexel = (flags & RdpC.RMidTexel) != 0;
		bool usesTexel0 = (flags & RdpC.RUsesTexel0) != 0;
		bool usesTexel1 = (flags & RdpC.RUsesTexel1) != 0;
		bool usesPipelinedTexel1 = (flags & RdpC.RUsesPipelinedTexel1) != 0;
		bool usesLod = (flags & RdpC.RUsesLod) != 0;
		bool convertOne = (flags & RdpC.RConvertOne) != 0;
		bool bilerp0 = (flags & RdpC.RBilerp0) != 0;
		bool bilerp1 = (flags & RdpC.RBilerp1) != 0;
		bool interlaceEn = (flags & RdpC.RInterlaceField) != 0;

		bool flip = (p.setup.flags & RdpC.TriFlip) != 0;

		int32 coverage;
		if (x >= span.fullLo && x <= span.fullHi)
			coverage = 0xff;
		else
		{
			coverage = ComputeCoverage(span, x);
			if (coverage == 0)
				return false;
			// If we're not using AA, only the first coverage bit is relevant.
			if (!aaEnable && (coverage & 1) == 0)
				return false;
		}
		int32 coverageCount = RdpC.BitCount(coverage);

		RdpDerived* derived = &p.derived;
		int32 dx = x - span.interpBaseX;
		int32 interpolationDirection = flip ? 1 : -1;
		int32* v = &pix.v[0];

		// Interpolate attributes (only what is used).
		RdpIv4 shade = .();
		if (p.needShade)
			InterpolateRgba(&span.rgba[0], &p.attr.drgbaDx[0], &p.attr.drgbaDy[0], dx, coverage, out shade);

		int32 sA = 0, tA = 0;
		int32 z = 0;
		int32 tile0 = p.setup.tile & 7;
		int32 tile1 = (tile0 + 1) & 7;
		int32 lodFrac = 0;
		if (p.needSt || p.needZ)
		{
			int32* dstzwDx = &p.attr.dstzwDx[0];
			int32* dstzwDy = &p.attr.dstzwDy[0];
			int32* stzw = &span.stzw[0];

			if (p.needSt)
			{
				int32 sDx = 0, tDx = 0, sDy = 0, tDy = 0;
				bool perspectiveOverflow = false;
				int32 sw = stzw[0] + (dstzwDx[0] & ~0x1f) * dx;
				int32 tw = stzw[1] + (dstzwDx[1] & ~0x1f) * dx;
				int32 ww = stzw[3] + (dstzwDx[3] & ~0x1f) * dx;
				if (perspective)
					PerspectiveDivide(sw >> 16, tw >> 16, ww >> 16, ref perspectiveOverflow, out sA, out tA);
				else
				{
					sA = sw >> 16; tA = tw >> 16;
				}

				if (usesLod)
				{
					int32 swDx = sw + interpolationDirection * (dstzwDx[0] & ~0x1f);
					int32 twDx = tw + interpolationDirection * (dstzwDx[1] & ~0x1f);
					int32 wwDx = ww + interpolationDirection * (dstzwDx[3] & ~0x1f);
					int32 swDy = sw + (dstzwDy[0] & ~0x7fff);
					int32 twDy = tw + (dstzwDy[1] & ~0x7fff);
					int32 wwDy = ww + (dstzwDy[3] & ~0x7fff);
					if (perspective)
					{
						PerspectiveDivide(swDx >> 16, twDx >> 16, wwDx >> 16, ref perspectiveOverflow, out sDx, out tDx);
						PerspectiveDivide(swDy >> 16, twDy >> 16, wwDy >> 16, ref perspectiveOverflow, out sDy, out tDy);
					}
					else
					{
						sDx = swDx >> 16; tDx = twDx >> 16;
						sDy = swDy >> 16; tDy = twDy >> 16;
					}

					ComputeLod2Cycle(ref tile0, ref tile1, out lodFrac, p.setup.tile >> 3, derived.minLod, sA, tA, sDx, tDx, sDy, tDy,
						perspectiveOverflow, (flags & RdpC.RTexLod) != 0, (flags & RdpC.RSharpenLod) != 0, (flags & RdpC.RDetailLod) != 0);
				}
			}

			if (p.needZ)
			{
				z = stzw[2] + dstzwDx[2] * dx;
				int32 snappedZ = z >> 10;
				int32 firstCoverage = RdpC.FindLsb(coverage);
				int32 yoff = firstCoverage >> 1;
				int32 xoff = ((firstCoverage & 1) << 1) + (yoff & 1);
				snappedZ <<= 2;
				snappedZ += xoff * (dstzwDx[2] >> 10) + yoff * (dstzwDy[2] >> 10);
				snappedZ >>= 5;
				z = RdpC.ClampZ(snappedZ);
			}
		}

		RdpIv4 texel0 = .(), texel1 = .();

		if (usesTexel0)
		{
			texel0 = SampleTexture(ref p.tiles[tile0], sA, tA, tlut, tlutType, sampleQuad, midTexel, false, bilerp0,
				&derived.factors[0], .());
		}

		// A very awkward mechanism where we peek into the next pixel, or in some cases, the next scanline's first pixel.
		if (usesPipelinedTexel1)
		{
			bool validLine = nextSpan.validLine != 0;
			bool longSpan = span.lodLength >= 8;
			bool endSpan = x == (flip ? span.endX : span.startX);

			if (endSpan && longSpan && validLine)
			{
				int32 sw = nextSpan.stzw[0] >> 16;
				int32 tw = nextSpan.stzw[1] >> 16;
				int32 ww = nextSpan.stzw[3] >> 16;
				if (perspective)
				{
					bool stOverflow = false;
					PerspectiveDivide(sw, tw, ww, ref stOverflow, out sA, out tA);
				}
				else
				{
					sA = sw; tA = tw;
				}
			}
			else
				InterpolateStSingle(&span.stzw[0], &p.attr.dstzwDx[0], dx + interpolationDirection, perspective, out sA, out tA);

			tile1 = tile0;
			usesTexel1 = true;
		}

		if (usesTexel1)
		{
			if (convertOne && !bilerp1)
				texel1 = TextureConvertFactors(texel0, &derived.factors[0]);
			else
			{
				texel1 = SampleTexture(ref p.tiles[tile1], sA, tA, tlut, tlutType, sampleQuad, midTexel, convertOne, bilerp1,
					&derived.factors[0], texel0);
			}
		}

		int32 rgbDith, alphaDith;
		DitherCoefficients(x, y >> (interlaceEn ? 1 : 0), p.dither >> 2, p.dither & 3, out rgbDith, out alphaDith);

		// Run combiner.
		v[4] = texel0.x; v[5] = texel0.y; v[6] = texel0.z; v[7] = texel0.w;
		v[8] = texel1.x; v[9] = texel1.y; v[10] = texel1.z; v[11] = texel1.w;
		v[12] = shade.x; v[13] = shade.y; v[14] = shade.z; v[15] = shade.w;
		v[16] = 0x20;
		v[17] = lodFrac;
		v[0] = 0; v[1] = 0; v[2] = 0; v[3] = 0;

		int32 alphaReference;
		int32 cr, cg, cb, ca;
		if (multiCycle)
		{
			RunCycle(v, &p.sel[0], out cr, out cg, out cb, out ca);

			if (alphaTest)
			{
				int32 clampedAlpha = RdpC.Clamp9(ca);
				int32 expandedAlpha = clampedAlpha + ((clampedAlpha + 1) >> 8);
				if (alphaCvgSelect)
				{
					int32 modulatedAlpha;
					if (cvgTimesAlpha)
						modulatedAlpha = (expandedAlpha * coverageCount + 4) >> 3;
					else
						modulatedAlpha = coverageCount << 5;
					expandedAlpha = modulatedAlpha;
				}
				else
					expandedAlpha += alphaDith;
				alphaReference = RdpC.Clamp(expandedAlpha, 0, 0xff);
			}
			else
				alphaReference = 0;

			v[0] = cr; v[1] = cg; v[2] = cb; v[3] = ca;
			// Pipelining, texel1 is promoted to texel0 in cycle1.
			v[4] = texel1.x; v[5] = texel1.y; v[6] = texel1.z; v[7] = texel1.w;
			v[8] = texel0.x; v[9] = texel0.y; v[10] = texel0.z; v[11] = texel0.w;
			RunCycle(v, &p.sel[16], out cr, out cg, out cb, out ca);
		}
		else
		{
			RunCycle(v, &p.sel[16], out cr, out cg, out cb, out ca);
			alphaReference = 0;
		}

		cr = RdpC.Clamp9(cr); cg = RdpC.Clamp9(cg); cb = RdpC.Clamp9(cb); ca = RdpC.Clamp9(ca);

		// Expands 0xff to 0x100 to avoid having to divide by 2**n - 1.
		int32 expAlpha = ca + ((ca + 1) >> 8);
		int32 modAlpha;
		if (cvgTimesAlpha)
		{
			modAlpha = (expAlpha * coverageCount + 4) >> 3;
			coverageCount = modAlpha >> 5;
		}
		else
			modAlpha = coverageCount << 5;

		if (alphaCvgSelect)
			expAlpha = modAlpha;
		else
			expAlpha += alphaDith;
		ca = RdpC.Clamp(expAlpha, 0, 0xff);
		// the 1-cycle alpha test reads the final (coverage / dither adjusted) alpha
		if (!multiCycle)
			alphaReference = ca;

		// After combiner, color can be modified to 0 through alpha-to-cvg, so check for potential write_enable here.
		if (aaEnable && coverageCount == 0)
			return false;

		if (alphaTest)
		{
			// (alpha_test_dither needs noise and is handled by the reference path)
			if (alphaReference < derived.blend[3])
				return false;
		}

		pix.combined = .(cr, cg, cb, ca);
		pix.zDith = (z << 9) | rgbDith;
		pix.coverageCount = coverageCount;
		pix.shadeAlpha = RdpC.Min(shade.w + alphaDith, 0xff);
		return true;
	}
}
