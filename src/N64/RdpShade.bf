// Per-pixel shading: coverage, interpolation, texture fetch, dither, color combiner.
// Derived from ParaLLEl-RDP (MIT license, Copyright (c) 2020 Themaister): shaders/shading.h, combiner.h, coverage.h,
// dither.h, noise.h. See ../../LICENSE-parallel-rdp.txt.
using System;

namespace BeefEmu.N64;

// Pixel pipeline registers (framebuffer registers of init_tile/finish_tile and the shaded result)
public class RdpPixelState
{
	// framebuffer registers
	public RdpIv4 cur;           // current_color (r, g, b, a)
	public bool colorDirty;
	public int32 curDepth, curDz;
	public bool depthDirty;
	public uint32 colorFbIndex;

	// result of shade_pixel
	public RdpIv4 combined;
	public int32 zDith;
	public int32 coverageCount;
	public int32 shadeAlpha;

	// noise.h
	public int32 noise;

	// combiner source slots of the optimized path (see RdpShadeFast.bf)
	public int32[64] v;
}

struct RdpCombIn
{
	public RdpIv4 cMuladd, cMulsub, cMul, cAdd;
	public RdpIv4 shade, combined, texel0, texel1;
	public int32 lodFrac, noise;
}

extension RdpRenderer
{
	static readonly uint8[16] sDitherMagic = .(0, 6, 1, 7, 4, 2, 5, 3, 3, 5, 2, 4, 7, 1, 6, 0);
	static readonly uint8[16] sDitherBayer = .(0, 4, 1, 5, 4, 0, 5, 1, 3, 7, 2, 6, 7, 3, 6, 2);

	// ---- noise.h ----
	public void ReseedNoise(uint32 x, uint32 y, uint32 primitiveOffset)
	{
		const uint32 NoisePrime = 1103515245;
		uint32 a = x, b = y, c = primitiveOffset;
		for (int i < 3)
		{
			uint32 na = ((a >> 8) ^ b) * NoisePrime;
			uint32 nb = ((b >> 8) ^ c) * NoisePrime;
			uint32 nc = ((c >> 8) ^ a) * NoisePrime;
			a = na; b = nb; c = nc;
		}
		mPix.noise = (int32)((a >> 16) & 0xffff);
	}

	[Inline] int32 NoiseGetCombiner() => ((mPix.noise & 7) << 6) | 0x20;
	[Inline] int32 NoiseGetDitherAlpha() => mPix.noise & 7;
	[Inline] int32 NoiseGetDitherColor() => mPix.noise & 0x1ff;
	[Inline] int32 NoiseGetBlendThreshold() => mPix.noise & 0xff;

	// ---- dither.h ----
	void DitherCoefficients(int32 x, int32 y, int32 modeRgb, int32 modeAlpha, out int32 rgbDither, out int32 alphaDither)
	{
		const int32 DitherSplat = (1 << 0) | (1 << 3) | (1 << 6);

		if (modeRgb < 2)
			rgbDither = (modeRgb == 0 ? (int32)sDitherMagic[(y & 3) * 4 + (x & 3)] : (int32)sDitherBayer[(y & 3) * 4 + (x & 3)]) * DitherSplat;
		else if (modeRgb == 2)
			rgbDither = NoiseGetDitherColor();
		else
			rgbDither = 0;

		if (modeAlpha == 3)
			alphaDither = 0;
		else
		{
			if (modeAlpha == 2)
				alphaDither = NoiseGetDitherAlpha();
			else
			{
				if (modeRgb >= 2)
					alphaDither = (modeRgb & 1) == 0 ? (int32)sDitherMagic[(y & 3) * 4 + (x & 3)] : (int32)sDitherBayer[(y & 3) * 4 + (x & 3)];
				else
					alphaDither = rgbDither & 7;

				if (modeAlpha == 1)
					alphaDither = ~alphaDither & 7;
			}
		}
	}

	// ---- coverage.h ----
	static int32 ComputeCoverage(RdpSpan* span, int32 x)
	{
		int32 clip = 0;
		int32 x8 = x << 3;
		for (int32 r < 4)
		{
			int32 xl = span.xleft[r];
			int32 xr = span.xright[r];
			int32 off0 = (r & 1) == 0 ? 0 : 2;
			int32 off1 = (r & 1) == 0 ? 4 : 6;
			int32 xs0 = (x8 + off0) & 0xffff;
			int32 xs1 = (x8 + off1) & 0xffff;
			if (xs0 < xl || xs0 >= xr) clip |= 1 << (r * 2);
			if (xs1 < xl || xs1 >= xr) clip |= 2 << (r * 2);
		}
		return ~clip & 0xff;
	}

	// ---- combiner.h ----
	[Inline] static int32 SpecialExpand(int32 v) => RdpC.Sext(v - 0x80, 9) + 0x80;

	[Inline] static int32 CombinerEquation(int32 a, int32 b, int32 c, int32 d)
	{
		// Sign-extend multiplier to 9 bits.
		var cc = RdpC.Sext(c, 9);
		// Need this to deal with very specific 9-bit sign bits ...
		var aa = SpecialExpand(a);
		var bb = SpecialExpand(b);
		var dd = SpecialExpand(d);
		int32 color = (aa - bb) * cc;
		color += 0x80;
		return (color >> 8) + dd;
	}

	static RdpIv4 SelectMuladd(ref RdpCombIn inp, int32 selRgb, int32 selAlpha)
	{
		RdpIv4 res;
		switch (selRgb)
		{
		case 0: res = inp.combined;
		case 1: res = inp.texel0;
		case 2: res = inp.texel1;
		case 4: res = inp.shade;
		case 7: res = .(inp.noise, inp.noise, inp.noise, 0);
		case 6: res = .(0x100, 0x100, 0x100, 0);
		default: res = inp.cMuladd;
		}
		res.w = SelectAlphaAddSub(ref inp, selAlpha, inp.cMuladd.w);
		return res;
	}

	[Inline] static int32 SelectAlphaAddSub(ref RdpCombIn inp, int32 sel, int32 constant)
	{
		switch (sel)
		{
		case 0: return inp.combined.w;
		case 1: return inp.texel0.w;
		case 2: return inp.texel1.w;
		case 4: return inp.shade.w;
		case 6: return 0x100;
		default: return constant;
		}
	}

	static RdpIv4 SelectMulsub(ref RdpCombIn inp, int32 selRgb, int32 selAlpha)
	{
		RdpIv4 res;
		switch (selRgb)
		{
		case 0: res = inp.combined;
		case 1: res = inp.texel0;
		case 2: res = inp.texel1;
		case 4: res = inp.shade;
		case 7:
			let k4 = (inp.cMulsub.y << 8) | inp.cMulsub.z;
			res = .(k4, k4, k4, 0);
		default: res = inp.cMulsub;
		}
		res.w = SelectAlphaAddSub(ref inp, selAlpha, inp.cMulsub.w);
		return res;
	}

	static RdpIv4 SelectMul(ref RdpCombIn inp, int32 selRgb, int32 selAlpha)
	{
		RdpIv4 res;
		switch (selRgb)
		{
		case 0: res = inp.combined;
		case 7: res = .(inp.combined.w, inp.combined.w, inp.combined.w, 0);
		case 1: res = inp.texel0;
		case 2: res = inp.texel1;
		case 4: res = inp.shade;
		case 8: res = .(inp.texel0.w, inp.texel0.w, inp.texel0.w, 0);
		case 9: res = .(inp.texel1.w, inp.texel1.w, inp.texel1.w, 0);
		case 11: res = .(inp.shade.w, inp.shade.w, inp.shade.w, 0);
		case 13: res = .(inp.lodFrac, inp.lodFrac, inp.lodFrac, 0);
		case 15:
			let k5 = (inp.cMul.y << 8) | inp.cMul.z;
			res = .(k5, k5, k5, 0);
		default: res = inp.cMul;
		}
		switch (selAlpha)
		{
		case 0: res.w = inp.lodFrac;
		case 1: res.w = inp.texel0.w;
		case 2: res.w = inp.texel1.w;
		case 4: res.w = inp.shade.w;
		default: res.w = inp.cMul.w;
		}
		return res;
	}

	static RdpIv4 SelectAdd(ref RdpCombIn inp, int32 selRgb, int32 selAlpha)
	{
		RdpIv4 res;
		switch (selRgb)
		{
		case 0: res = inp.combined;
		case 1: res = inp.texel0;
		case 2: res = inp.texel1;
		case 4: res = inp.shade;
		case 6: res = .(0x100, 0x100, 0x100, 0);
		default: res = inp.cAdd;
		}
		res.w = SelectAlphaAddSub(ref inp, selAlpha, inp.cAdd.w);
		return res;
	}

	static RdpIv4 CombinerCycle0(ref RdpCombIn inp, int32* rgb, int32* alpha, int32 alphaDith,
		int32 coverage, bool cvgTimesAlpha, bool alphaCvgSelect, bool alphaTest, out int32 alphaTestReference)
	{
		let muladd = SelectMuladd(ref inp, rgb[0], alpha[0]);
		let mulsub = SelectMulsub(ref inp, rgb[1], alpha[1]);
		let mul = SelectMul(ref inp, rgb[2], alpha[2]);
		let add = SelectAdd(ref inp, rgb[3], alpha[3]);

		RdpIv4 combined = .(
			CombinerEquation(muladd.x, mulsub.x, mul.x, add.x),
			CombinerEquation(muladd.y, mulsub.y, mul.y, add.y),
			CombinerEquation(muladd.z, mulsub.z, mul.z, add.z),
			CombinerEquation(muladd.w, mulsub.w, mul.w, add.w));

		if (alphaTest)
		{
			int32 clampedAlpha = RdpC.Clamp9(combined.w);
			// Expands 0xff to 0x100 to avoid having to divide by 2**n - 1.
			int32 expandedAlpha = clampedAlpha + ((clampedAlpha + 1) >> 8);

			if (alphaCvgSelect)
			{
				int32 modulatedAlpha;
				if (cvgTimesAlpha)
					modulatedAlpha = (expandedAlpha * coverage + 4) >> 3;
				else
					modulatedAlpha = coverage << 5;
				expandedAlpha = modulatedAlpha;
			}
			else
				expandedAlpha += alphaDith;

			alphaTestReference = RdpC.Clamp(expandedAlpha, 0, 0xff);
		}
		else
			alphaTestReference = 0;

		return combined;
	}

	static RdpIv4 CombinerCycle1(ref RdpCombIn inp, int32* rgb, int32* alpha, int32 alphaDith,
		ref int32 coverage, bool cvgTimesAlpha, bool alphaCvgSelect)
	{
		let muladd = SelectMuladd(ref inp, rgb[0], alpha[0]);
		let mulsub = SelectMulsub(ref inp, rgb[1], alpha[1]);
		let mul = SelectMul(ref inp, rgb[2], alpha[2]);
		let add = SelectAdd(ref inp, rgb[3], alpha[3]);

		RdpIv4 combined = .(
			RdpC.Clamp9(CombinerEquation(muladd.x, mulsub.x, mul.x, add.x)),
			RdpC.Clamp9(CombinerEquation(muladd.y, mulsub.y, mul.y, add.y)),
			RdpC.Clamp9(CombinerEquation(muladd.z, mulsub.z, mul.z, add.z)),
			RdpC.Clamp9(CombinerEquation(muladd.w, mulsub.w, mul.w, add.w)));

		// Expands 0xff to 0x100 to avoid having to divide by 2**n - 1.
		int32 expandedAlpha = combined.w + ((combined.w + 1) >> 8);

		int32 modulatedAlpha;
		if (cvgTimesAlpha)
		{
			modulatedAlpha = (expandedAlpha * coverage + 4) >> 3;
			coverage = modulatedAlpha >> 5;
		}
		else
			modulatedAlpha = coverage << 5;

		if (alphaCvgSelect)
			expandedAlpha = modulatedAlpha;
		else
			expandedAlpha += alphaDith;

		combined.w = RdpC.Clamp(expandedAlpha, 0, 0xff);
		return combined;
	}

	// ---- shading.h: shade_pixel ----
	// Returns true if the pixel should be processed by the framebuffer stage (mPix holds the result).
	bool ShadePixelRef(RdpPrim* p, RdpSpan* span, RdpSpan* nextSpan, int32 x, int32 y)
	{
		let pix = mPix;
		int32 setupFlags = p.setup.flags;
		int32 flags = p.staticFlags;

		bool tlut = (flags & RdpC.RTlut) != 0;
		bool tlutType = (flags & RdpC.RTlutType) != 0;
		bool sampleQuad = (flags & RdpC.RSampleQuad) != 0;
		bool cvgTimesAlpha = (flags & RdpC.RCvgTimesAlpha) != 0;
		bool alphaCvgSelect = (flags & RdpC.RAlphaCvgSelect) != 0;
		bool perspective = (flags & RdpC.RPerspective) != 0;
		bool texLodEn = (flags & RdpC.RTexLod) != 0;
		bool sharpenLodEn = (flags & RdpC.RSharpenLod) != 0;
		bool detailLodEn = (flags & RdpC.RDetailLod) != 0;
		bool aaEnable = (flags & RdpC.RAa) != 0;
		bool multiCycle = (flags & RdpC.RMultiCycle) != 0;
		bool interlaceEn = (flags & RdpC.RInterlaceField) != 0;
		bool fillEn = (flags & RdpC.RFill) != 0;
		bool copyEn = (flags & RdpC.RCopy) != 0;
		bool alphaTest = (flags & RdpC.RAlphaTest) != 0;
		bool alphaTestDither = (flags & RdpC.RAlphaTestDither) != 0;
		bool midTexel = (flags & RdpC.RMidTexel) != 0;
		bool usesTexel0 = (flags & RdpC.RUsesTexel0) != 0;
		bool usesTexel1 = (flags & RdpC.RUsesTexel1) != 0;
		bool usesPipelinedTexel1 = (flags & RdpC.RUsesPipelinedTexel1) != 0;
		bool usesLod = (flags & RdpC.RUsesLod) != 0;
		bool convertOne = (flags & RdpC.RConvertOne) != 0;
		bool bilerp0 = (flags & RdpC.RBilerp0) != 0;
		bool bilerp1 = (flags & RdpC.RBilerp1) != 0;

		if ((flags & RdpC.RNeedNoise) != 0)
			ReseedNoise((uint32)x, (uint32)y, p.primIndex);

		bool flip = (setupFlags & RdpC.TriFlip) != 0;

		if (copyEn)
		{
			bool valid = x >= span.startX && x <= span.endX;
			if (!valid)
				return false;

			int32 fbSize, dxMask, dxShift;
			CopyFbInfo(out fbSize, out dxMask, out dxShift);

			int32 s, t, sOffset;
			InterpolateStCopy(span, &p.attr.dstzwDx[0], x, perspective, flip, dxMask, dxShift, out s, out t, out sOffset);

			int32 tile0 = p.setup.tile & 7;
			int32 texel0 = SampleTextureCopy(ref p.tiles[tile0], s, t, sOffset, tlut, fbSize);
			pix.zDith = texel0;
			pix.coverageCount = RdpC.CoverageCopy;

			if (alphaTest && fbSize == 2 && (texel0 & 1) == 0)
				return false;
			return true;
		}
		else if (fillEn)
		{
			pix.coverageCount = RdpC.CoverageFill;
			return x >= span.startX && x <= span.endX;
		}

		int32 coverage = ComputeCoverage(span, x);

		// There is no way we can gain coverage here.
		if (coverage == 0)
			return false;

		int32 coverageCount = RdpC.BitCount(coverage);

		// If we're not using AA, only the first coverage bit is relevant.
		if (!aaEnable && (coverage & 1) == 0)
			return false;

		RdpDerived* derived = &p.derived;

		int32 dx = x - span.interpBaseX;
		int32 interpolationDirection = flip ? 1 : -1;

		// Interpolate attributes.
		RdpIv4 shade;
		InterpolateRgba(&span.rgba[0], &p.attr.drgbaDx[0], &p.attr.drgbaDy[0], dx, coverage, out shade);

		int32 sA = 0, tA = 0, sDx = 0, tDx = 0, sDy = 0, tDy = 0;
		int32 z;
		bool perspectiveOverflow = false;
		{
			int32* dstzwDx = &p.attr.dstzwDx[0];
			int32* dstzwDy = &p.attr.dstzwDy[0];
			int32* stzw = &span.stzw[0];
			int32 sw = stzw[0] + (dstzwDx[0] & ~0x1f) * dx;
			int32 tw = stzw[1] + (dstzwDx[1] & ~0x1f) * dx;
			int32 ww = stzw[3] + (dstzwDx[3] & ~0x1f) * dx;
			int32 swDx = 0, twDx = 0, wwDx = 0, swDy = 0, twDy = 0, wwDy = 0;

			if (usesLod)
			{
				swDx = sw + interpolationDirection * (dstzwDx[0] & ~0x1f);
				twDx = tw + interpolationDirection * (dstzwDx[1] & ~0x1f);
				wwDx = ww + interpolationDirection * (dstzwDx[3] & ~0x1f);
				swDy = sw + (dstzwDy[0] & ~0x7fff);
				twDy = tw + (dstzwDy[1] & ~0x7fff);
				wwDy = ww + (dstzwDy[3] & ~0x7fff);
			}

			if (perspective)
			{
				PerspectiveDivide(sw >> 16, tw >> 16, ww >> 16, ref perspectiveOverflow, out sA, out tA);
				if (usesLod)
				{
					PerspectiveDivide(swDx >> 16, twDx >> 16, wwDx >> 16, ref perspectiveOverflow, out sDx, out tDx);
					PerspectiveDivide(swDy >> 16, twDy >> 16, wwDy >> 16, ref perspectiveOverflow, out sDy, out tDy);
				}
			}
			else
			{
				sA = sw >> 16; tA = tw >> 16;
				if (usesLod)
				{
					sDx = swDx >> 16; tDx = twDx >> 16;
					sDy = swDy >> 16; tDy = twDy >> 16;
				}
			}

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

		// Sample textures.
		int32 tile0 = p.setup.tile & 7;
		int32 tile1 = (tile0 + 1) & 7;
		int32 maxLevel = p.setup.tile >> 3;
		int32 minLod = derived.minLod;

		int32 lodFrac = 0;
		if (usesLod)
		{
			ComputeLod2Cycle(ref tile0, ref tile1, out lodFrac, maxLevel, minLod, sA, tA, sDx, tDx, sDy, tDy,
				perspectiveOverflow, texLodEn, sharpenLodEn, detailLodEn);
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
		RdpIv4 combined;
		int32 alphaReference;
		RdpCombIn ci = default;
		ci.shade = shade;
		ci.texel0 = texel0;
		ci.texel1 = texel1;
		ci.lodFrac = lodFrac;
		ci.noise = NoiseGetCombiner();
		if (multiCycle)
		{
			ci.cMuladd = ConstV(ref derived.c[0].muladd);
			ci.cMulsub = ConstV(ref derived.c[0].mulsub);
			ci.cMul = ConstV(ref derived.c[0].mul);
			ci.cAdd = ConstV(ref derived.c[0].add);

			ci.combined = CombinerCycle0(ref ci, &p.combRgb0[0], &p.combAlpha0[0], alphaDith, coverageCount, cvgTimesAlpha,
				alphaCvgSelect, alphaTest, out alphaReference);

			ci.cMuladd = ConstV(ref derived.c[1].muladd);
			ci.cMulsub = ConstV(ref derived.c[1].mulsub);
			ci.cMul = ConstV(ref derived.c[1].mul);
			ci.cAdd = ConstV(ref derived.c[1].add);

			// Pipelining, texel1 is promoted to texel0 in cycle1.
			RdpIv4 tmpTexel = ci.texel0;
			ci.texel0 = ci.texel1;
			ci.texel1 = tmpTexel;

			// Resample the noise at some arbitrary other offset.
			if ((flags & RdpC.RNeedNoiseDual) != 0)
			{
				ReseedNoise((uint32)(x + 1023), (uint32)(y + 7), p.primIndex + 11);
				ci.noise = NoiseGetCombiner();
			}

			combined = CombinerCycle1(ref ci, &p.combRgb1[0], &p.combAlpha1[0], alphaDith, ref coverageCount, cvgTimesAlpha,
				alphaCvgSelect);
		}
		else
		{
			ci.cMuladd = ConstV(ref derived.c[1].muladd);
			ci.cMulsub = ConstV(ref derived.c[1].mulsub);
			ci.cMul = ConstV(ref derived.c[1].mul);
			ci.cAdd = ConstV(ref derived.c[1].add);

			combined = CombinerCycle1(ref ci, &p.combRgb1[0], &p.combAlpha1[0], alphaDith, ref coverageCount, cvgTimesAlpha,
				alphaCvgSelect);
			alphaReference = combined.w;
		}

		// After combiner, color can be modified to 0 through alpha-to-cvg, so check for potential write_enable here.
		if (aaEnable && coverageCount == 0)
			return false;

		if (alphaTest)
		{
			int32 alphaThreshold;
			if (alphaTestDither)
				alphaThreshold = NoiseGetBlendThreshold();
			else
				alphaThreshold = derived.blend[3];

			if (alphaReference < alphaThreshold)
				return false;
		}

		pix.combined = combined;
		pix.zDith = (z << 9) | rgbDith;
		pix.coverageCount = coverageCount;
		// Shade alpha needs to be passed separately since it might affect the blending stage.
		pix.shadeAlpha = RdpC.Min(shade.w + alphaDith, 0xff);
		return true;
	}

	[Inline] static RdpIv4 ConstV(ref int32[4] a) => .(a[0], a[1], a[2], a[3]);

	void CopyFbInfo(out int32 fbSize, out int32 dxMask, out int32 dxShift)
	{
		switch (mFbFmt)
		{
		case RdpC.FbI4: fbSize = 0; dxMask = 0; dxShift = 0;
		case RdpC.FbI8: fbSize = 1; dxMask = ~7; dxShift = 3;
		case RdpC.Fb5551, RdpC.FbIa88: fbSize = 2; dxMask = ~3; dxShift = 2;
		default: fbSize = 4; dxMask = ~1; dxShift = 1;
		}
	}
}
