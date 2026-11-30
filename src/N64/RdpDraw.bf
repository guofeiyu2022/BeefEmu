// Primitive state deduction, span setup and the rasterization loop.
// Derived from ParaLLEl-RDP (MIT license, Copyright (c) 2020 Themaister): rdp_renderer.cpp (draw_shaded_primitive,
// build_derived_attributes, deduce_*), shaders/span_setup.comp. See ../../LICENSE-parallel-rdp.txt.
using System;

namespace BeefEmu.N64;

extension RdpRenderer
{
	// ---- derived setup ----
	static int32 NormalizeDzpix(int32 dz)
	{
		if (dz >= 0x8000)
			return 0x8000;
		else if (dz == 0)
			return 1;
		int32 bit = RdpC.FindMsb(dz);
		return 1 << (bit + 1);
	}

	static int32 DzCompressCpu(int32 dz)
	{
		int32 val = 0;
		if ((dz & 0xff00) != 0) val |= 8;
		if ((dz & 0xf0f0) != 0) val |= 4;
		if ((dz & 0xcccc) != 0) val |= 2;
		if ((dz & 0xaaaa) != 0) val |= 1;
		return val;
	}

	static void EncodeRgb(int32* v, uint32 color)
	{
		v[0] = (int32)((color >> 24) & 0xff);
		v[1] = (int32)((color >> 16) & 0xff);
		v[2] = (int32)((color >> 8) & 0xff);
	}

	static void EncodeAlpha(int32* v, uint32 color)
	{
		v[3] = (int32)(color & 0xff);
	}

	void BuildCombinerConstants(RdpPrim* p, int32 cycle)
	{
		int32* rgb = cycle == 0 ? &mCombRgb0[0] : &mCombRgb1[0];
		int32* alpha = cycle == 0 ? &mCombAlpha0[0] : &mCombAlpha1[0];
		RdpCombConst* output = &p.derived.c[cycle];
		*output = default;

		// mul-add (rgb: env 5 / primitive 3)
		switch (rgb[0])
		{
		case 5: EncodeRgb(&output.muladd[0], mEnvColor);
		case 3: EncodeRgb(&output.muladd[0], mPrimColor);
		default:
		}

		switch (rgb[1])
		{
		case 5: EncodeRgb(&output.mulsub[0], mEnvColor);
		case 3: EncodeRgb(&output.mulsub[0], mPrimColor);
		case 7: EncodeRgb(&output.mulsub[0], (uint32)mConvert[4] << 8); // K4 (9 bit value)
		case 6:
			output.mulsub[0] = mKeyCenter[0];
			output.mulsub[1] = mKeyCenter[1];
			output.mulsub[2] = mKeyCenter[2];
		default:
		}

		switch (rgb[2])
		{
		case 3: EncodeRgb(&output.mul[0], mPrimColor);
		case 5: EncodeRgb(&output.mul[0], mEnvColor);
		case 10: EncodeRgb(&output.mul[0], 0x01010101U * (mPrimColor & 0xff));
		case 12: EncodeRgb(&output.mul[0], 0x01010101U * (mEnvColor & 0xff));
		case 14: EncodeRgb(&output.mul[0], 0x01010101U * (uint32)mPrimLodFrac);
		case 15: EncodeRgb(&output.mul[0], (uint32)mConvert[5] << 8); // K5
		case 6:
			output.mul[0] = mKeyScale[0];
			output.mul[1] = mKeyScale[1];
			output.mul[2] = mKeyScale[2];
		default:
		}

		switch (rgb[3])
		{
		case 3: EncodeRgb(&output.add[0], mPrimColor);
		case 5: EncodeRgb(&output.add[0], mEnvColor);
		default:
		}

		switch (alpha[0])
		{
		case 3: EncodeAlpha(&output.muladd[0], mPrimColor);
		case 5: EncodeAlpha(&output.muladd[0], mEnvColor);
		default:
		}

		switch (alpha[1])
		{
		case 3: EncodeAlpha(&output.mulsub[0], mPrimColor);
		case 5: EncodeAlpha(&output.mulsub[0], mEnvColor);
		default:
		}

		switch (alpha[2])
		{
		case 3: EncodeAlpha(&output.mul[0], mPrimColor);
		case 5: EncodeAlpha(&output.mul[0], mEnvColor);
		case 6: EncodeAlpha(&output.mul[0], (uint32)mPrimLodFrac);
		default:
		}

		switch (alpha[3])
		{
		case 3: EncodeAlpha(&output.add[0], mPrimColor);
		case 5: EncodeAlpha(&output.add[0], mEnvColor);
		default:
		}
	}

	void BuildDerived(RdpPrim* p, ref RdpAttr attr)
	{
		RdpDerived* d = &p.derived;
		*d = default;
		if (mUsePrimDepth)
		{
			d.dz = mPrimDz & 0xffff;
			d.dzCompressed = DzCompressCpu(d.dz);
		}
		else
		{
			int32 dzdx = attr.dstzwDx[2] >> 16;
			int32 dzdy = attr.dstzwDy[2] >> 16;
			int32 dzpix = (dzdx < 0 ? (~dzdx & 0x7fff) : dzdx) + (dzdy < 0 ? (~dzdy & 0x7fff) : dzdy);
			dzpix = NormalizeDzpix(dzpix);
			d.dz = dzpix;
			d.dzCompressed = DzCompressCpu(dzpix);
		}

		BuildCombinerConstants(p, 0);
		BuildCombinerConstants(p, 1);

		for (int i < 4)
		{
			d.fog[i] = (int32)((mFogColor >> (24 - 8 * i)) & 0xff);
			d.blend[i] = (int32)((mBlendColor >> (24 - 8 * i)) & 0xff);
		}
		d.fillColor = mFillColor;
		d.minLod = mMinLevel & 0xff;
		for (int i < 4) d.factors[i] = (int32)(int16)mConvert[i];
	}

	// ---- static state deduction (rdp_renderer.cpp) ----
	static bool CombAccessesTexel0(int32* rgb, int32* alpha)
	{
		return rgb[0] == 1 || rgb[1] == 1 || rgb[2] == 1 || rgb[3] == 1 || rgb[2] == 8 ||
			alpha[0] == 1 || alpha[1] == 1 || alpha[2] == 1 || alpha[3] == 1;
	}

	static bool CombAccessesLodFrac(int32* rgb, int32* alpha)
	{
		return rgb[2] == 13 || alpha[2] == 0;
	}

	static bool CombAccessesTexel1(int32* rgb, int32* alpha)
	{
		return rgb[0] == 2 || rgb[1] == 2 || rgb[2] == 2 || rgb[3] == 2 || rgb[2] == 9 ||
			alpha[0] == 2 || alpha[1] == 2 || alpha[2] == 2 || alpha[3] == 2;
	}

	void DeduceStaticState(RdpPrim* p, int32 tile, int32 maxLodLevelIn)
	{
		int32 flags = mStaticFlags;
		flags &= ~(RdpC.RNeedNoise | RdpC.RNeedNoiseDual);
		int32 dither = mDither;

		int32* rgb0 = &mCombRgb0[0];
		int32* alpha0 = &mCombAlpha0[0];
		int32* rgb1 = &mCombRgb1[0];
		int32* alpha1 = &mCombAlpha1[0];

		// ---- deduce_static_texture_state ----
		flags &= ~RdpC.RStaticTexFormat;
		bool multi = (flags & RdpC.RMultiCycle) != 0;

		if ((flags & RdpC.RFill) == 0)
		{
			int32 fmt = mTiles[tile].fmt;
			int32 siz = mTiles[tile].size;

			if ((flags & RdpC.RCopy) == 0)
			{
				bool usesTexel0, usesTexel1, usesPipelinedTexel1, usesLodFrac;
				if (multi)
				{
					usesTexel0 = CombAccessesTexel0(rgb0, alpha0) || CombAccessesTexel1(rgb1, alpha1);
					usesTexel1 = CombAccessesTexel1(rgb0, alpha0) || CombAccessesTexel0(rgb1, alpha1);
					usesPipelinedTexel1 = false;
					usesLodFrac = CombAccessesLodFrac(rgb0, alpha0) || CombAccessesLodFrac(rgb1, alpha1);
				}
				else
				{
					usesTexel0 = CombAccessesTexel0(rgb1, alpha1);
					usesTexel1 = false;
					usesPipelinedTexel1 = CombAccessesTexel1(rgb1, alpha1);
					usesLodFrac = false;
				}

				if (usesTexel1 && (flags & RdpC.RConvertOne) != 0)
					usesTexel0 = true;

				flags &= ~(RdpC.RUsesTexel0 | RdpC.RUsesTexel1 | RdpC.RUsesPipelinedTexel1 | RdpC.RUsesLod);
				if (usesTexel0) flags |= RdpC.RUsesTexel0;
				if (usesTexel1) flags |= RdpC.RUsesTexel1;
				if (usesPipelinedTexel1) flags |= RdpC.RUsesPipelinedTexel1;
				if (usesLodFrac || (flags & RdpC.RTexLod) != 0) flags |= RdpC.RUsesLod;
			}
		}

		// ---- deduce_noise_state ----
		if ((dither & 3) == 2 || ((dither >> 2) & 3) == 2)
		{
			flags |= RdpC.RNeedNoise;
		}
		else if ((flags & (RdpC.RCopy | RdpC.RFill)) == 0)
		{
			if ((flags & RdpC.RMultiCycle) != 0)
				if (rgb0[0] == 7)
					flags |= RdpC.RNeedNoise;

			if (rgb1[0] == 7)
				flags |= RdpC.RNeedNoise;

			// If both cycles use noise, they need to observe different values.
			if ((flags & RdpC.RMultiCycle) != 0 && rgb0[0] == 7 && rgb1[0] == 7)
				flags |= RdpC.RNeedNoiseDual;

			if ((flags & (RdpC.RAlphaTest | RdpC.RAlphaTestDither)) == (RdpC.RAlphaTest | RdpC.RAlphaTestDither))
				flags |= RdpC.RNeedNoise;
		}

		// ---- normalize_static_state ----
		if ((flags & RdpC.RFill) != 0)
		{
			flags = RdpC.RFill;
			dither = 0;
		}
		else if ((flags & RdpC.RCopy) != 0)
		{
			flags &= (RdpC.RCopy | RdpC.RTlut | RdpC.RTlutType | RdpC.RUsesTexel0 | RdpC.RStaticTexFormat | RdpC.RTexLod |
				RdpC.RDetailLod | RdpC.RPerspective | RdpC.RAlphaTest);
			dither = 0;
		}
		else if ((flags & (RdpC.RMultiCycle | RdpC.RUsesPipelinedTexel1)) == 0)
			flags &= ~(RdpC.RBilerp1 | RdpC.RConvertOne);

		p.staticFlags = flags;
		p.dither = dither;
	}

	// ---- span setup (span_setup.comp, 1x scaling) ----
	void ComputeSpan(RdpPrim* p, int32 y, RdpSpan* span)
	{
		RdpTriSetup* setup = &p.setup;
		RdpAttr* attr = &p.attr;
		RdpScissor* scissor = &p.scissor;

		bool flip = (setup.flags & RdpC.TriFlip) != 0;
		bool interlaceEn = (setup.flags & RdpC.TriInterlaceField) != 0;
		bool keepOddField = (setup.flags & RdpC.TriInterlaceKeepOdd) != 0;

		// Interpolate RGBA, STZW to their scanline.
		{
			bool doOffset = (setup.flags & RdpC.TriDoOffset) != 0;
			bool skipXfrac = (setup.flags & RdpC.TriSkipXfrac) != 0;
			int32 yInterpolationBase = setup.yh >> 2;
			int32 dy = y - yInterpolationBase;

			int32 xh = setup.xh + dy * (setup.dxhdy << 2);

			int32[4] rgbaDiff = default;
			int32[4] stzwDiff = default;

			// In do_offset mode, varyings are latched at last subpixel line instead of first (for some reason).
			if (doOffset)
			{
				xh += 3 * setup.dxhdy;
				for (int i < 4)
				{
					int32 deh = attr.drgbaDe[i] & ~0x1ff;
					int32 dyh = attr.drgbaDy[i] & ~0x1ff;
					rgbaDiff[i] = deh - (deh >> 2) - dyh + (dyh >> 2);

					deh = attr.dstzwDe[i] & ~0x1ff;
					dyh = attr.dstzwDy[i] & ~0x1ff;
					stzwDiff[i] = deh - (deh >> 2) - dyh + (dyh >> 2);
				}
			}

			int32 baseX = xh >> 15;
			int32 xfrac = skipXfrac ? 0 : ((xh >> 7) & 0xff);

			for (int i < 4)
			{
				int32 rgba = attr.rgba[i] + dy * attr.drgbaDe[i];
				rgba = ((rgba & ~0x1ff) + rgbaDiff[i] - xfrac * ((attr.drgbaDx[i] >> 8) & ~1)) & ~0x3ff;
				span.rgba[i] = rgba;

				int32 stzw = attr.stzw[i] + dy * attr.dstzwDe[i];
				stzw = ((stzw & ~0x1ff) + stzwDiff[i] - xfrac * ((attr.dstzwDx[i] >> 8) & ~1)) & ~0x3ff;
				span.stzw[i] = stzw;
			}
			span.interpBaseX = baseX;
		}

		// Check Y dimension.
		int32 yhInterpolationBase = setup.yh & ~3;
		int32 ymInterpolationBase = setup.ym;

		int32 ySub = y * 4;
		int32 ylo = RdpC.Max(setup.yh, scissor.ylo);
		int32 yhi = RdpC.Min(setup.yl, scissor.yhi);

		int32[4] xleft = ?;
		int32[4] xright = ?;
		bool[4] invalidLine = ?;
		for (int k < 4)
		{
			int32 ys = ySub + (int32)k;
			bool clipY = ys < ylo || ys >= yhi;

			int32 xh = setup.xh + (ys - yhInterpolationBase) * setup.dxhdy;
			int32 xm = setup.xm + (ys - yhInterpolationBase) * setup.dxmdy;
			int32 xl = setup.xl + (ys - ymInterpolationBase) * setup.dxldy;
			if (ys < setup.ym)
				xl = xm;

			// If we have overflows, we can become sensitive to this in invalid_line check.
			xl = RdpC.Sext(xl, 27);
			xh = RdpC.Sext(xh, 27);

			// quantize_x: 16.16 -> 16.3 with sticky bit
			int32 xhShifted = (xh >> 12) | ((xh & 0xfff) != 0 ? 1 : 0);
			int32 xlShifted = (xl >> 12) | ((xl & 0xfff) != 0 ? 1 : 0);

			if (flip) { xleft[k] = xhShifted; xright[k] = xlShifted; }
			else { xleft[k] = xlShifted; xright[k] = xhShifted; }

			invalidLine[k] = (xleft[k] >> 1) > (xright[k] >> 1);
			if (clipY) invalidLine[k] = true;
		}

		int32 loScissor = scissor.xlo << 1;
		int32 hiScissor = scissor.xhi << 1;

		bool allOver = true, allUnder = true, allInvalid = true;
		for (int k < 4)
		{
			if (!(RdpC.Min(xleft[k], xright[k]) >= hiScissor)) allOver = false;
			if (!(RdpC.Max(xleft[k], xright[k]) < loScissor)) allUnder = false;
		}

		int32 minLeft = 0x7fffffff, maxRight = -0x7fffffff - 1;
		for (int k < 4)
		{
			int32 xl = RdpC.Min(RdpC.Max(xleft[k], loScissor), hiScissor);
			int32 xr = RdpC.Min(RdpC.Max(xright[k], loScissor), hiScissor);
			if (invalidLine[k]) { xl = 0xffff; xr = 0; }
			else allInvalid = false;
			span.xleft[k] = xl;
			span.xright[k] = xr;
			if (xl < minLeft) minLeft = xl;
			if (xr > maxRight) maxRight = xr;
		}

		int32 startX = minLeft >> 3;
		int32 endX = maxRight >> 3;

		span.startX = startX;
		span.endX = endX;

		// pixels whose 8 coverage samples are all inside every sub-scanline's [xleft, xright) range
		int32 maxLeft = 0, minRight = 0x7fffffff;
		for (int k < 4)
		{
			if (span.xleft[k] > maxLeft) maxLeft = span.xleft[k];
			if (span.xright[k] < minRight) minRight = span.xright[k];
		}
		span.fullLo = (maxLeft + 7) >> 3;
		span.fullHi = (minRight - 7) >> 3;
		span.validLine = (!allInvalid && !allOver && !allUnder) ? 1 : 0;

		if (interlaceEn)
			if ((y & 1) != (keepOddField ? 1 : 0))
				span.validLine = 0;

		int32 lodLength = flip ? (endX - span.interpBaseX) : (span.interpBaseX - startX);
		span.lodLength = (int32)(int16)lodLength;
	}

	// ---- draw_shaded_primitive ----
	void DrawPrimitive(ref RdpTriSetup setupIn, ref RdpAttr attrIn)
	{
		let p = mPrim;
		p.setup = setupIn;

		// fixup_triangle_setup
		int32 startY = p.setup.yh & ~3;
		if (p.setup.ym < startY)
			p.setup.ym = 0x7fff;

		if ((mStaticFlags & RdpC.RInterlaceField) != 0)
		{
			p.setup.flags |= RdpC.TriInterlaceField;
			if ((mStaticFlags & RdpC.RInterlaceKeepOdd) != 0)
				p.setup.flags |= RdpC.TriInterlaceKeepOdd;
		}

		if ((mStaticFlags & (RdpC.RCopy | RdpC.RFill)) != 0)
			p.setup.flags |= RdpC.TriFillCopyRaster;

		p.attr = attrIn;
		if (mUsePrimDepth)
		{
			p.attr.stzw[2] = mPrimDepth;
			p.attr.dstzwDx[2] = 0;
			p.attr.dstzwDe[2] = 0;
			p.attr.dstzwDy[2] = 0;
		}

		BuildDerived(p, ref attrIn);
		p.scissor = mScissor;

		DeduceStaticState(p, p.setup.tile & 7, p.setup.tile >> 3);

		p.dbFlags = mDbFlags;
		p.coverageMode = mCoverageMode;
		p.zMode = mZMode;
		for (int i < 4)
		{
			p.combRgb0[i] = mCombRgb0[i];
			p.combAlpha0[i] = mCombAlpha0[i];
			p.combRgb1[i] = mCombRgb1[i];
			p.combAlpha1[i] = mCombAlpha1[i];
			p.blend0[i] = mBlend0[i];
			p.blend1[i] = mBlend1[i];
		}
		for (int i < 8) p.tiles[i] = mTiles[i];
		BuildCombinerTables(p);
		p.needDepthLoad = p.needZ || mFbAlias;

		// The noise seed observes every primitive, even those which are completely clipped.
		p.primIndex = mPrimitiveCounter++;

		if (GpuActive)
		{
			mGpu.BeforeCpuItem();
			if (!mGpuCompare)
			{
				mGpu.AddPrimitive(p, mFbWidth);
				return;
			}
		}
		if (mFbWidth != 0) RasterizeCpu(p);
		if (GpuActive) mGpu.AddPrimitive(p, mFbWidth);
	}

	// CPU rasterization of a prepared primitive
	void RasterizeCpu(RdpPrim* p)
	{
		// allocate_span_jobs
		int32 minActiveSubScanline = RdpC.Max(p.setup.yh, p.scissor.ylo);
		int32 minActiveLine = minActiveSubScanline >> 2;
		int32 maxActiveSubScanline = RdpC.Min(p.setup.yl - 1, p.scissor.yhi - 1);
		int32 maxActiveLine = maxActiveSubScanline >> 2;
		if (maxActiveLine < minActiveLine) return;

		// Need to poke into next scanline validation for certain workarounds.
		int32 height = RdpC.Max(maxActiveLine - minActiveLine + 2, 0);
		height = RdpC.Min(height, 1024);

		for (int32 i < height)
			ComputeSpan(p, minActiveLine + i, &mSpans[i]);

		let pix = mPix;
		bool fillEn = (p.staticFlags & RdpC.RFill) != 0;
		bool copyEn = (p.staticFlags & RdpC.RCopy) != 0;
		int32 fbWidth = (int32)mFbWidth;
		if (copyEn && !mFbAlias && !sReference)
		{
			CopyRows(p, minActiveLine, maxActiveLine, height);
			return;
		}


		for (int32 y = minActiveLine; y <= maxActiveLine; y++)
		{
			int32 row = y - minActiveLine;
			if (row >= height) break;
			RdpSpan* span = &mSpans[row];
			if (span.validLine == 0) continue;
			int32 nextRow = row + 1;
			if (nextRow >= (int32)SpanCap) nextRow = row;
			RdpSpan* nextSpan = &mSpans[nextRow];

			int32 x0 = RdpC.Max(span.startX, 0);
			int32 x1 = RdpC.Min(span.endX, fbWidth - 1);
			for (int32 x = x0; x <= x1; x++)
			{
				if (!ShadePixel(p, span, nextSpan, x, y))
					continue;
				mPixelsShaded++;

				uint32 colorIndex = mFbAddrIndex + mFbWidth * (uint32)y + (uint32)x;
				uint32 depthIndex = mDepthAddrIndex + mFbWidth * (uint32)y + (uint32)x;
				pix.colorFbIndex = colorIndex;
				pix.colorDirty = false;
				pix.depthDirty = false;
				LoadVramColor(colorIndex);
				if (p.needDepthLoad)
					LoadVramDepth(depthIndex);

				if ((pix.coverageCount & RdpC.CoverageFill) != 0 && fillEn)
					FillColor(p.derived.fillColor);
				else if ((pix.coverageCount & RdpC.CoverageCopy) != 0 && copyEn)
					CopyPipeline(pix.zDith);
				else
					DepthBlend(p);

				StoreVramColor(colorIndex);
				StoreVramDepth(depthIndex);
			}
		}
	}
}
