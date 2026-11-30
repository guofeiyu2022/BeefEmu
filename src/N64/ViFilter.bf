// The video interface's picture filters on the CPU (ParaLLEl-RDP's video_interface.cpp + shaders vi_fetch / vi_divot / vi_scale / extract_vram, MIT,
// Copyright (c) 2020 Themaister, see ../../LICENSE-parallel-rdp.txt): anti-aliasing fetch filter (blends partially covered edge pixels with their
// neighbours), divot filter (median of three, removes single bad pixels), bilinear scaling with 5-bit weights and gamma / gamma dither.
//
// The stages work on a "sample image": with the GPU renderer's internal upscaling it is the F x F planes of the multisampled framebuffer, otherwise the
// plain framebuffer in RDRAM. A texel is packed as r | g << 8 | b << 16 | coverage << 24 (coverage 0..7).
using System;

namespace BeefEmu.N64;

// where the VI reads its pixels from (extract_vram.comp: fetch_color)
struct ViSource
{
	public uint32* ram32;      // real RDRAM (scale 1)
	public uint8* hidden;
	public uint32 maskHalf, mask32;
	public uint8* planes;      // F * F planes read back from the GPU (scale > 1)
	public uint8* hiddenPlanes;
	public uint32 stride, hiddenStride;
	public int32 baseIdx, count; // first pixel (framebuffer pixel index) of every plane and the number of pixels in it
	public int32 f, l, mask;
	public int32 pitch, fbOff;
	public bool is16, aa;

	public uint32 Fetch(int32 sx, int32 sy)
	{
		uint32 slice = 0;
		int32 cx = sx;
		int32 cy = sy;
		if (f > 1)
		{
			slice = (uint32)(sy & mask) * (uint32)f + (uint32)(sx & mask);
			cx = sx >> l;
			cy = sy >> l;
		}
		int32 lin = cy * pitch + cx + fbOff;
		uint32 r, g, b, a;
		if (is16)
		{
			uint32 w, h;
			if (f == 1)
			{
				uint32 idx = (uint32)lin & maskHalf;
				w = ((uint16*)ram32)[idx ^ 1];
				h = hidden[idx];
			}
			else
			{
				int32 rel = lin - baseIdx;
				if (rel < 0 || rel >= count) return 0x07000000;
				w = ((uint16*)(planes + (int)slice * (int)stride))[(uint32)rel ^ 1];
				h = hiddenPlanes != null ? hiddenPlanes[(int)slice * (int)hiddenStride + rel] : 0;
			}
			r = (w >> 8) & 0xf8;
			g = (w >> 3) & 0xf8;
			b = (w << 2) & 0xf8;
			a = ((w & 1) << 2) | (h & 3);
		}
		else
		{
			uint32 w;
			if (f == 1)
				w = ram32[(uint32)lin & mask32];
			else
			{
				int32 rel = lin - baseIdx;
				if (rel < 0 || rel >= count) return 0x07000000;
				w = ((uint32*)(planes + (int)slice * (int)stride))[rel];
			}
			r = w >> 24;
			g = (w >> 16) & 0xff;
			b = (w >> 8) & 0xff;
			a = (w >> 5) & 7;
		}
		if (!aa) a = 7;
		return r | g << 8 | b << 16 | a << 24;
	}
}

// stage 4 of RefreshFiltered for a range of source lines (see there)
class ViScaleJob
{
	public uint32* dst, cur;
	public int32 curStride, curX, curY;
	public int32* colBase, colFrac;
	public int32 outCols, f, l, hiW, dx0, hscanStart, vscanStart, vstart;
	public bool bilinear, gammaOn, gammaDither, serrate, fieldOdd;
	public uint32 frame, ysub, yscale;

	static int32 Lerp5(int32 a, int32 b, int32 w) => (a + (((b - a) * w + 16) >> 5)) & 0xff;

	public void Run(int32 dyA, int32 dyB)
	{
		let gamma = ViLutData.Gamma;
		for (int32 dy = dyA; dy < dyB; dy++)
		{
			if (serrate && (dy & 1) != (fieldOdd ? 1 : 0)) continue;
			uint32 y0 = ysub + yscale * (uint32)(dy - vstart);
			for (int32 j < f)
			{
				uint32 yy = (y0 << l) + (uint32)j * yscale;
				int32 by = (int32)(yy >> 11);
				int32 fy = (int32)((yy >> 6) & 31);
				int32 outRow = (dy - vscanStart) * f + j;
				uint32* o = dst + (int64)outRow * hiW + (int64)(dx0 - hscanStart) * f;
				uint32* r0 = cur + (int64)(by + curY) * curStride + curX;
				uint32* r1 = r0 + curStride;
				for (int32 n < outCols)
				{
					int32 bx = colBase[n];
					uint32 c00 = r0[bx];
					int32 cr, cg, cb;
					if (bilinear)
					{
						int32 fx = colFrac[n];
						uint32 c10 = r0[bx + 1], c01 = r1[bx], c11 = r1[bx + 1];
						int32 r00 = Lerp5((int32)(c00 & 0xff), (int32)(c01 & 0xff), fy), r10 = Lerp5((int32)(c10 & 0xff), (int32)(c11 & 0xff), fy);
						int32 g00 = Lerp5((int32)(c00 >> 8 & 0xff), (int32)(c01 >> 8 & 0xff), fy), g10 = Lerp5((int32)(c10 >> 8 & 0xff), (int32)(c11 >> 8 & 0xff), fy);
						int32 b00 = Lerp5((int32)(c00 >> 16 & 0xff), (int32)(c01 >> 16 & 0xff), fy), b10 = Lerp5((int32)(c10 >> 16 & 0xff), (int32)(c11 >> 16 & 0xff), fy);
						cr = Lerp5(r00, r10, fx);
						cg = Lerp5(g00, g10, fx);
						cb = Lerp5(b00, b10, fx);
					}
					else
					{
						cr = (int32)(c00 & 0xff);
						cg = (int32)(c00 >> 8 & 0xff);
						cb = (int32)(c00 >> 16 & 0xff);
					}
					if (gammaOn)
					{
						if (gammaDither)
						{
							uint32 nz = Vi.ViNoise(n, outRow, frame);
							cr = gamma[(cr << 6) + (int32)(nz & 0x3f) + 256];
							cg = gamma[(cg << 6) + (int32)((nz >> 6) & 0x3f) + 256];
							cb = gamma[(cb << 6) + (int32)(((nz >> 9) & 0x38) | (nz & 7)) + 256];
						}
						else
						{
							cr = gamma[cr]; cg = gamma[cg]; cb = gamma[cb];
						}
					}
					else if (gammaDither)
					{
						uint32 nz = Vi.ViNoise(n, outRow, frame);
						cr = Math.Min(cr + (int32)(nz & 1), 255);
						cg = Math.Min(cg + (int32)((nz >> 1) & 1), 255);
						cb = Math.Min(cb + (int32)((nz >> 2) & 1), 255);
					}
					o[n] = 0xff000000 | (uint32)cr << 16 | (uint32)cg << 8 | (uint32)cb;
				}
			}
		}
	}
}

class ViWorker
{
	public ViScaleJob job;
	public int32 a, b;
	public System.Threading.Thread thread;
	public void Main() { job.Run(a, b); }
}

extension Vi
{
	static uint32 Median3(uint32 l, uint32 c, uint32 r)
	{
		uint32 a = l, b = c, d = r;
		if (a < b) { let t = a; a = b; b = t; }
		if (b < d) { let t = b; b = d; d = t; }
		if (a < b) { let t = a; a = b; b = t; }
		return b;
	}

	// vi_fetch.frag: partially covered pixels are blended against the second lowest / second highest neighbour
	static uint32 AaFilter(uint32 mid, uint32 leftUp, uint32 rightUp, uint32 toLeft, uint32 toRight, uint32 leftDown, uint32 rightDown)
	{
		uint32 cov = mid >> 24;
		if (cov == 7) return mid;
		int32 coeff = 7 - (int32)cov;
		uint32 res = cov << 24;
		for (int ch < 3)
		{
			int32 shift = (int32)ch * 8;
			int32 m = (int32)((mid >> shift) & 0xff);
			int32 lo = m, hi = m, secondLo = m, secondHi = m;
			uint32[6] cand = .(leftUp, rightUp, toLeft, toRight, leftDown, rightDown);
			for (int i < 6)
			{
				if ((cand[i] >> 24) != 7) continue;
				int32 c = (int32)((cand[i] >> shift) & 0xff);
				secondLo = Math.Min(secondLo, Math.Max(c, lo));
				secondHi = Math.Max(secondHi, Math.Min(c, hi));
				lo = Math.Min(c, lo);
				hi = Math.Max(c, hi);
			}
			int32 offset = secondLo + secondHi - (m << 1);
			int32 v = (m + (((offset * coeff) + 4) >> 3)) & 0xff;
			res |= (uint32)v << shift;
		}
		return res;
	}

	static int32 Lerp5(int32 a, int32 b, int32 l) => (a + (((b - a) * l + 16) >> 5)) & 0xff;

	// the noise of noise.h (seeded per output pixel and frame)
	public static uint32 ViNoise(int32 x, int32 y, uint32 frame)
	{
		const uint32 Prime = 1103515245;
		uint32 a = (uint32)x, b = (uint32)y, c = frame;
		for (int i < 3)
		{
			let na = ((a >> 8) ^ b) * Prime;
			let nb = ((b >> 8) ^ c) * Prime;
			let nc = ((c >> 8) ^ a) * Prime;
			a = na; b = nb; c = nc;
		}
		return (a >> 16) & 0xffff;
	}

	// Produces the picture of one frame into dst ((hscanLen * f) pixels per row, rows relative to vscanStart), f = 1 for the plain framebuffer or the
	// GPU renderer's upscale factor. The geometry is the one of Refresh() (ares' software VI): every output pixel advances the source position by
	// XScale (1/1024 sample) / YScale (1/2048 sample), the f x f sub-pixels of an output pixel advance by 1/f of that.
	// Returns false when the picture could not be produced (the caller then falls back to the plain scan-out).
	bool RefreshFiltered(uint32* dst, int32 f, int32 dx0, int32 dx1, int32 dy0, int32 dy1, int32 hscanStart, int32 vscanStart, int32 hscanLen)
	{
		if (mColorDepth != 2 && mColorDepth != 3) return false;
		if (dy1 <= dy0 || dx1 <= dx0 || mWidth == 0) return false;
		bool aa = mAntialias < 2;          // VI_CONTROL_META_AA: edge pixels are blended
		bool bilinear = mAntialias < 3;    // VI_CONTROL_META_SCALE: interpolate between source pixels
		bool divot = mDivot;
		bool gammaOn = mGamma;
		bool gammaDither = mGammaDither;
		int32 l = f == 4 ? 2 : (f == 2 ? 1 : 0);
		uint32 mask = (uint32)(f - 1);
		bool is16 = mColorDepth == 2;
		uint32 bpp = is16 ? 2 : 4;
		int32 pixLog2 = is16 ? 1 : 2;
		int32 pitch = (int32)mWidth;
		uint32 ramSize = mSys.mRdram.mSize;

		// extent of the sample space that the output touches
		uint32 xLast = mXsubpixel + mXscale * (uint32)(dx1 - 1 - (int32)mHstart);
		uint32 yLast = mYsubpixel + mYscale * (uint32)(dy1 - 1 - (int32)mVstart);
		uint32 maxX = (((xLast << l) + (uint32)(f - 1) * mXscale) >> 10);
		uint32 maxY = (((yLast << l) + (uint32)(f - 1) * mYscale) >> 11);
		if (maxX > 4096 * (uint32)f || maxY > 2048 * (uint32)f) return false;
		int32 w = (int32)maxX + 2;   // texels 0 .. w - 1 are needed (bilinear reads one more)
		int32 h = (int32)maxY + 2;

		ViSource src = default;
		src.f = f; src.l = l; src.mask = (int32)mask;
		src.pitch = pitch;
		src.is16 = is16;
		src.aa = aa;
		src.fbOff = (int32)((mDramAddress & ~(bpp - 1)) >> (uint32)pixLog2);
		// the part of the framebuffer that the VI reads (with the borders of the filters), in pixels
		let gpu = mSys.mRdp.mRenderer.mGpu;
		int64 cxMax = ((int64)(w + 3) >> l) + 1;
		int64 cyMax = ((int64)(h + 1) >> l) + 1;
		int64 loPix = (int64)src.fbOff - pitch - 4;
		int64 hiPix = (int64)src.fbOff + cyMax * pitch + cxMax + 2;
		if (loPix < 0) loPix = 0;
		loPix &= ~1L; // whole words
		int64 pixels = hiPix - loPix;
		bool rangeOk = pixels > 0 && (pixels << pixLog2) <= RdpGpu.ScanMax;

		// the GPU video interface (tools/vi.comp): same stages as below, at 1x it reads the real RDRAM, upscaled the multisampled one
		if (rangeOk && sGpuVi && gpu != null && gpu.HasVi)
		{
			ViParams vp = default;
			vp.pitch = pitch; vp.fbOff = src.fbOff; vp.l = l;
			vp.flags = (is16 ? 1 : 0) | (aa ? 2 | 256 : 0) | (divot ? 512 : 0) | (bilinear ? 8 : 0) | (gammaOn ? 16 : 0) | (gammaDither ? 32 : 0) | (mSerrate ? 64 : 0);
			vp.w = w; vp.h = h; vp.rw = w + 6; vp.aw = w + 2;
			vp.outCols = (dx1 - dx0) * f; vp.rows = dy1 - dy0; vp.dx0 = dx0; vp.dy0 = dy0;
			vp.hscanStart = hscanStart; vp.vscanStart = vscanStart; vp.hiW = hscanLen * f; vp.hstart = (int32)mHstart;
			vp.vstart = (int32)mVstart; vp.field = mField == 0 ? 1 : 0;
			vp.xsub = mXsubpixel; vp.xscale = mXscale; vp.ysub = mYsubpixel; vp.yscale = mYscale; vp.frame = (uint32)mFrames;
			if (gpu.RunVi(ref vp, (uint32)(loPix << pixLog2), (uint32)(pixels << pixLog2), pixLog2, !mSerrate, dst, mHeight * f)) return true;
		}

		if (f == 1)
		{
			src.ram32 = mSys.mRdram.Data;
			src.hidden = mSys.mRdram.HiddenData;
			src.mask32 = (ramSize >> 2) - 1;
			src.maskHalf = (ramSize >> 1) - 1;
		}
		else
		{
			// the planes read back from the GPU
			if (gpu == null || !rangeOk) return false;
			if (!gpu.ReadScanout((uint32)(loPix << pixLog2), (uint32)(pixels << pixLog2), pixLog2, is16)) return false;
			src.planes = gpu.ScanPtr;
			src.stride = gpu.mScanStride;
			src.hiddenPlanes = is16 ? gpu.ScanHiddenPtr : null;
			src.hiddenStride = gpu.mScanHiddenStride;
			src.baseIdx = (int32)(gpu.mScanBase >> (uint32)pixLog2);
			src.count = (int32)(gpu.mScanBytes >> (uint32)pixLog2);
		}

		// stage 1: raw texels of x in [-3, w + 2], y in [-1, h]
		int32 rw = w + 6, rh = h + 2;
		int64 rawCount = (int64)rw * rh;
		if (rawCount > 24 * 1024 * 1024) return false;
		EnsureTex(rawCount);
		uint32* raw = mTexA;
		for (int32 y < rh)
		{
			uint32* row = raw + (int64)y * rw;
			int32 sy = y - 1;
			for (int32 x < rw)
				row[x] = src.Fetch(x - 3, sy);
		}
		// texel (x, y) of the current image: cur[(y + curY) * curStride + x + curX]
		uint32* cur = raw;
		int32 curStride = rw, curX = 3, curY = 1;

		// stage 2: anti-aliasing fetch filter (only partially covered texels change), needs x in [-1, w], y in [0, h - 1]
		if (aa)
		{
			int32 aw = w + 2;
			EnsureTex2((int64)aw * h);
			uint32* aaImg = mTexB;
			for (int32 y < h)
			{
				uint32* o = aaImg + (int64)y * aw;
				for (int32 x < aw)
				{
					int32 sx = x - 1;
					uint32* c = raw + (int64)(y + 1) * rw + (sx + 3);
					uint32 mid = c[0];
					o[x] = (mid >> 24) == 7 ? mid : AaFilter(mid, c[-rw - 1], c[-rw + 1], c[-2], c[2], c[rw - 1], c[rw + 1]);
				}
			}
			cur = aaImg;
			curStride = aw; curX = 1; curY = 0;
		}

		// stage 3: divot filter (median of three neighbours), needs x in [0, w - 1], y in [0, h - 1]
		if (divot)
		{
			EnsureTex3((int64)w * h);
			uint32* dv = mTexC;
			for (int32 y < h)
			{
				uint32* o = dv + (int64)y * w;
				uint32* c = cur + (int64)(y + curY) * curStride + curX;
				for (int32 x < w)
				{
					uint32 left = c[x - 1], mid = c[x], right = c[x + 1];
					if ((left >> 24 & mid >> 24 & right >> 24) == 7) { o[x] = mid; continue; }
					uint32 r = Median3(left & 0xff, mid & 0xff, right & 0xff);
					uint32 g = Median3(left >> 8 & 0xff, mid >> 8 & 0xff, right >> 8 & 0xff);
					uint32 b = Median3(left >> 16 & 0xff, mid >> 16 & 0xff, right >> 16 & 0xff);
					o[x] = r | g << 8 | b << 16 | (mid & 0xff000000);
				}
			}
			cur = dv;
			curStride = w; curX = 0; curY = 0;
		}

		// stage 4: scale to the output (bilinear), gamma. Rows are independent, so big pictures are split over a few threads.
		int32 hiW = hscanLen * f;
		int32 outCols = (dx1 - dx0) * f;
		EnsureCols(outCols);
		{
			uint32 x0 = mXsubpixel + mXscale * (uint32)(dx0 - (int32)mHstart);
			int32 n = 0;
			for (int32 dx = dx0; dx < dx1; dx++)
			{
				for (int32 i < f)
				{
					uint32 xx = (x0 << l) + (uint32)i * mXscale;
					mColBase[n] = (int32)(xx >> 10);
					mColFrac[n] = (int32)((xx >> 5) & 31);
					n++;
				}
				x0 += mXscale;
			}
		}

		let job = scope ViScaleJob();
		job.dst = dst; job.cur = cur; job.curStride = curStride; job.curX = curX; job.curY = curY;
		job.colBase = mColBase; job.colFrac = mColFrac; job.outCols = outCols;
		job.f = f; job.l = l; job.hiW = hiW; job.dx0 = dx0; job.hscanStart = hscanStart; job.vscanStart = vscanStart;
		job.bilinear = bilinear; job.gammaOn = gammaOn; job.gammaDither = gammaDither;
		job.frame = (uint32)mFrames; job.ysub = mYsubpixel; job.yscale = mYscale; job.vstart = (int32)mVstart;
		job.serrate = mSerrate; job.fieldOdd = mField == 0;

		int32 rows = dy1 - dy0;
		int64 outPixels = (int64)rows * f * outCols;
		int32 threads = 1;
		if (outPixels >= 300000)
			threads = Math.Min(Math.Min(Platform.BfpSystem_GetNumLogicalCPUs(null), 8), rows);
		if (threads <= 1)
			job.Run(dy0, dy1);
		else
		{
			// the calling thread does the first chunk, the others run on helper threads
			let workers = scope ViWorker[threads - 1];
			for (int32 t = 1; t < threads; t++)
			{
				let wk = new ViWorker();
				wk.job = job;
				wk.a = dy0 + (int32)((int64)rows * t / threads);
				wk.b = dy0 + (int32)((int64)rows * (t + 1) / threads);
				wk.thread = new System.Threading.Thread(new => wk.Main);
				workers[t - 1] = wk;
			}
			for (let wk in workers) wk.thread.Start(false);
			job.Run(dy0, dy0 + (int32)((int64)rows / threads));
			for (let wk in workers)
			{
				wk.thread.Join();
				delete wk.thread;
				delete wk;
			}
		}
		return true;
	}

	void EnsureTex(int64 count)
	{
		if (mTexACap >= count) return;
		if (mTexA != null) Internal.StdFree(mTexA);
		mTexA = (uint32*)Internal.StdMalloc((int)(count * 4));
		mTexACap = count;
	}

	void EnsureTex2(int64 count)
	{
		if (mTexBCap >= count) return;
		if (mTexB != null) Internal.StdFree(mTexB);
		mTexB = (uint32*)Internal.StdMalloc((int)(count * 4));
		mTexBCap = count;
	}

	void EnsureTex3(int64 count)
	{
		if (mTexCCap >= count) return;
		if (mTexC != null) Internal.StdFree(mTexC);
		mTexC = (uint32*)Internal.StdMalloc((int)(count * 4));
		mTexCCap = count;
	}

	void EnsureCols(int32 count)
	{
		if (mColCap >= count) return;
		if (mColBase != null) Internal.StdFree(mColBase);
		if (mColFrac != null) Internal.StdFree(mColFrac);
		mColBase = (int32*)Internal.StdMalloc(count * 4);
		mColFrac = (int32*)Internal.StdMalloc(count * 4);
		mColCap = count;
	}
}
