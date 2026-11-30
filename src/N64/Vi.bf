// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
// Port of ares/n64/vi (vi.cpp, io.cpp): Video Interface timing, interrupts and registers. The picture is produced by
// the software path of VI::refresh() (no Vulkan): 15/24 bpp scan-out of the RDRAM framebuffer (phase 3 improves this).
using System;

namespace BeefEmu.N64;

class Vi
{
	public const int Width = 640;
	public const int MaxHeight = 576;

	N64System mSys;
	public int64 mClock;

	// struct IO
	uint32 mColorDepth;    // n2
	bool mGammaDither, mGamma, mDivot, mSerrate;
	uint32 mAntialias;     // n2
	uint32 mReserved;
	public uint32 mDramAddress; // n24
	public uint32 mWidth;       // n12
	uint32 mCoincidence = 256;  // n10
	uint32 mHsyncWidth, mColorBurstWidth, mVsyncWidth, mColorBurstHsync, mHalfLinesPerField, mQuarterLineDuration, mLeapPattern;
	uint32[2] mHsyncLeap;
	uint32 mHend, mHstart, mVend, mVstart, mColorBurstEnd, mColorBurstStart;
	uint32 mXscale, mXsubpixel, mYscale, mYsubpixel;
	// internal
	uint32 mVcounter;      // n9
	uint32 mField;         // n1
	uint32 mLeapCounter;   // n3

	uint32 mClockFraction;
	uint32 mInactiveCounter;

	public bool mRefreshed;        // ares: vi.refreshed (cleared by the CPU loop)
	public bool mFramePending;     // a screen->frame() happened: Refresh() should be run by the host
	public int64 mFrames;          // number of frames produced (vstart hits + inactive heartbeats)
	public int64 mIntRaised;       // number of VI interrupts raised (diagnostics)

	public uint32* mPixels;        // ARGB8888, Width * MaxHeight
	public int32 mHeight = 480;    // visible output height (480 NTSC / 576 PAL)
	public uint32* mHiPixels;      // ARGB8888, (Width * F) x (mHeight * F): the picture sampled from the GPU renderer's upscaled framebuffer
	int32 mHiCap;                  // F the buffer was allocated for
	public int32 mOutScale = 1;    // F of the last Refresh(): 1 = mPixels is the output, F > 1 = mHiPixels is
	public static bool sGpuVi = true;   // N64_VI_GPU=0 keeps the filters on the CPU even when the GPU can do them
	uint32* mTexA, mTexB, mTexC;   // working images of the filter stages
	int64 mTexACap, mTexBCap, mTexCCap;
	int32* mColBase, mColFrac;     // per output column: source texel and 5-bit weight
	int32 mColCap;

	public this(N64System sys)
	{
		mSys = sys;
		mPixels = new uint32[Width * MaxHeight]*;
		String env = scope .();
		if (Environment.GetEnvironmentVariable("N64_VI_GPU", env) case .Ok) sGpuVi = env != "0";
	}

	public ~this()
	{
		delete mPixels;
		if (mHiPixels != null) Internal.StdFree(mHiPixels);
		if (mTexA != null) Internal.StdFree(mTexA);
		if (mTexB != null) Internal.StdFree(mTexB);
		if (mTexC != null) Internal.StdFree(mTexC);
		if (mColBase != null) Internal.StdFree(mColBase);
		if (mColFrac != null) Internal.StdFree(mColFrac);
	}

	public bool Active => mColorDepth != 0;
	public uint32 ColorDepth => mColorDepth;
	public uint32 DramAddress => mDramAddress;
	public uint32 Origin => mDramAddress;
	public uint32 FieldBit => mField;

	void StepClocks(uint32 clocks)
	{
		uint64 scaled = (uint64)clocks * N64System.Frequency + mClockFraction;
		mClock += (int64)(scaled / mSys.VideoFrequency);
		mClockFraction = (uint32)(scaled % mSys.VideoFrequency);
	}

	public void Power()
	{
		mClock = 0;
		mColorDepth = 0;
		mGammaDither = mGamma = mDivot = mSerrate = false;
		mAntialias = 0;
		mReserved = 0;
		mDramAddress = 0;
		mWidth = 0;
		mCoincidence = 256;
		mHsyncWidth = mColorBurstWidth = mVsyncWidth = mColorBurstHsync = mHalfLinesPerField = mQuarterLineDuration = mLeapPattern = 0;
		mHsyncLeap[0] = mHsyncLeap[1] = 0;
		mHend = mHstart = mVend = mVstart = mColorBurstEnd = mColorBurstStart = 0;
		mXscale = mXsubpixel = mYscale = mYsubpixel = 0;
		mVcounter = 0;
		mField = 0;
		mLeapCounter = 0;
		mRefreshed = false;
		mFramePending = false;
		mClockFraction = 0;
		mInactiveCounter = 0;
		mFrames = 0;
		mIntRaised = 0;
		mHeight = mSys.IsPal ? 576 : 480;
		for (int i < Width * MaxHeight) mPixels[i] = 0xff000000;
	}

	void RaiseVi()
	{
		mIntRaised++;
		mSys.mMi.Raise(.VI);
	}

	public void Main()
	{
		while (mClock < 0)
		{
			if (Active)
			{
				mVcounter = (mVcounter + 1) & 0x1ff;
				int32 halfline = (int32)(mVcounter << 1 | mField);
				if (halfline >= (int32)mHalfLinesPerField + 1)
				{
					mVcounter = 0;
					mField = (mField + ((mHalfLinesPerField & 1) == 0 ? 1U : 0U)) & 1;
					if (++mLeapCounter == 5) mLeapCounter = 0;
					mLeapCounter &= 7;
				}

				if (mVcounter == mVstart >> 1)
				{
					mRefreshed = true;
					mFramePending = true; // screen->frame()
					mFrames++;
					mSys.OnFrame();
				}

				if ((mHalfLinesPerField & 1) != 0)
				{
					// progressive
					if (mVcounter == mCoincidence >> 1)
					{
						RaiseVi();
					}
				}
				else
				{
					// interlaced
					if ((mCoincidence & 1) != 0)
					{
						if (mVcounter == mCoincidence >> 1)
							RaiseVi();
					}
					if ((mCoincidence & 1) == 0)
					{
						int32 hl = (int32)(mVcounter << 1 | mField);
						if (mField == 0 && hl == (int32)mCoincidence)
							RaiseVi();
						if (mField != 0 && hl + 1 == (int32)mCoincidence)
							RaiseVi();
						if (mField == 0 && hl == (int32)mHalfLinesPerField && mCoincidence == 0)
							RaiseVi();
					}
				}

				uint32 lineDuration = mQuarterLineDuration + 1;
				if (mVcounter == 1)
					lineDuration = mHsyncLeap[(mLeapPattern >> (int)mLeapCounter) & 1];
				StepClocks(lineDuration);
			}
			else
			{
				// Arbitrarily call screen->frame() every once in a while to keep the UI responsive.
				// We do that every 200 simulated lines of 0x800 quarter-clocks.
				mVcounter = 0;
				if (++mInactiveCounter >= 200)
				{
					mInactiveCounter = 0;
					mRefreshed = true;
					mFrames++;
					mSys.OnFrame();
				}
				StepClocks(0x800);
			}
		}
	}

	static uint32 Expand5(uint32 v) => (v << 3) | (v >> 2);

	// vi.cpp: refresh() (software path), writes into mPixels (640 x mHeight)
	public void Refresh()
	{
		mFramePending = false;
		mSys.mRdp.GpuFlush();
		bool pal = mSys.IsPal;
		mHeight = pal ? 576 : 480;

		if (!mSerrate)
		{
			// progressive: start from black like a freshly cleared screen
			for (int i < Width * mHeight) mPixels[i] = 0xff000000;
		}

		int32 hscanStart = pal ? 128 : 108;
		int32 vscanStart = pal ? 44 : 34;
		int32 hscanLen = 640;
		int32 vscanLen = pal ? 576 : 480;
		int32 hscanStop = hscanStart + hscanLen;
		int32 vscanStop = vscanStart + vscanLen;

		int32 dy0 = (int32)mVstart;
		int32 dy1 = (int32)mVend; if (dy1 < dy0) dy1 = vscanStop;
		int32 dx0 = (int32)mHstart;
		int32 dx1 = (int32)mHend;

		dy0 = Math.Max(vscanStart, dy0);
		dy1 = Math.Min(vscanStop, dy1);
		dx0 = Math.Max(hscanStart, dx0);
		dx1 = Math.Min(hscanStop, dx1);

		// Undocumented VI guard-band "hardware bug" (match parallel-RDP)
		if (dx0 >= hscanStart) dx0 += 8;
		if (dx1 < hscanStop) dx1 -= 7;

		uint32 pitch = mWidth;
		let ram = mSys.mRdram;

		// filtered scan-out (ViFilter.bf); with the GPU renderer's internal upscaling the output is (640 * F) x (mHeight * F) and always comes from here
		mOutScale = 1;
		int32 f = mSys.mRdp.GpuScale;
		bool done = false;
		uint32* dst = mPixels;
		if (f > 1)
		{
			EnsureHi(f);
			dst = mHiPixels;
			if (!mSerrate)
				for (int i < Width * f * mHeight * f) mHiPixels[i] = 0xff000000;
		}
		done = RefreshFiltered(dst, f, dx0, dx1, dy0, dy1, hscanStart, vscanStart, hscanLen);

		if (!done && mColorDepth == 2)
		{
			// 15bpp
			uint32 y0 = mYsubpixel + mYscale * (uint32)(dy0 - (int32)mVstart);
			for (int32 dy = dy0; dy < dy1; dy++)
			{
				if (!mSerrate || (dy & 1) == (mField == 0 ? 1 : 0))
				{
					uint32 address = mDramAddress + (y0 >> 11) * pitch * 2;
					uint32* line = mPixels + (dy - vscanStart) * hscanLen;
					uint32 x0 = mXsubpixel + mXscale * (uint32)(dx0 - (int32)mHstart);
					for (int32 dx = dx0; dx < dx1; dx++)
					{
						uint32 data = (uint32)ram.Read(Sz.Half, address + (x0 >> 10) * 2, .VI_DMA);
						uint32 r = Expand5(data >> 11 & 31);
						uint32 g = Expand5(data >> 6 & 31);
						uint32 b = Expand5(data >> 1 & 31);
						line[dx - hscanStart] = 0xff000000 | r << 16 | g << 8 | b;
						x0 += mXscale;
					}
				}
				y0 += mYscale;
			}
		}

		if (!done && mColorDepth == 3)
		{
			// 24bpp (32-bit RGBA8888 in memory)
			uint32 y0 = mYsubpixel + mYscale * (uint32)(dy0 - (int32)mVstart);
			for (int32 dy = dy0; dy < dy1; dy++)
			{
				if (!mSerrate || (dy & 1) == (mField == 0 ? 1 : 0))
				{
					uint32 address = mDramAddress + (y0 >> 11) * pitch * 4;
					uint32* line = mPixels + (dy - vscanStart) * hscanLen;
					uint32 x0 = mXsubpixel + mXscale * (uint32)(dx0 - (int32)mHstart);
					for (int32 dx = dx0; dx < dx1; dx++)
					{
						uint32 data = (uint32)ram.Read(Sz.Word, address + (x0 >> 10) * 4, .VI_DMA);
						line[dx - hscanStart] = 0xff000000 | data >> 8;
						x0 += mXscale;
					}
				}
				y0 += mYscale;
			}
		}

		// when the upscaled framebuffer cannot be read the plain picture is repeated F times
		if (f > 1)
		{
			if (!done)
			{
				EnsureHi(f);
				ReplicateHi(f);
			}
			mOutScale = f;
		}
	}

	void EnsureHi(int32 f)
	{
		if (mHiPixels != null && mHiCap == f) return;
		if (mHiPixels != null) Internal.StdFree(mHiPixels);
		mHiPixels = (uint32*)Internal.StdMalloc((int)(Width * f) * (MaxHeight * f) * 4);
		mHiCap = f;
		for (int i < Width * f * MaxHeight * f) mHiPixels[i] = 0xff000000;
	}

	void ReplicateHi(int32 f)
	{
		int32 shift = f == 4 ? 2 : 1;
		int32 hiW = Width * f;
		for (int32 y < mHeight * f)
		{
			uint32* src = mPixels + (y >> shift) * Width;
			uint32* dst = mHiPixels + y * hiW;
			for (int32 x < hiW) dst[x] = src[x >> shift];
		}
	}

	// io.cpp
	public uint32 ReadWord(uint32 addressIn)
	{
		let address = (addressIn & 0x3f) >> 2;
		uint32 data = 0;

		switch (address)
		{
		case 0: // VI_CONTROL
			data = mColorDepth & 3;
			if (mGammaDither) data |= 1 << 2;
			if (mGamma) data |= 1 << 3;
			if (mDivot) data |= 1 << 4;
			data |= mReserved & (1 << 5);
			if (mSerrate) data |= 1 << 6;
			data |= mReserved & (1 << 7);
			data |= (mAntialias & 3) << 8;
			data |= mReserved & 0xfc00;
		case 1: data = mDramAddress & 0xff'ffff;   // VI_DRAM_ADDRESS
		case 2: data = mWidth & 0xfff;             // VI_H_WIDTH
		case 3: data = mCoincidence & 0x3ff;       // VI_V_INTR
		case 4: // VI_V_CURRENT_LINE
			data = (mField & 1) | (mVcounter & 0x1ff) << 1;
			mSys.mCpu.ForceSynchronize();
		case 5: // VI_TIMING
			data = (mHsyncWidth & 0xff) | (mColorBurstWidth & 0xff) << 8 | (mVsyncWidth & 0xf) << 16 | (mColorBurstHsync & 0x3ff) << 20;
		case 6: data = mHalfLinesPerField & 0x3ff; // VI_V_SYNC
		case 7: data = (mQuarterLineDuration & 0xfff) | (mLeapPattern & 0x1f) << 16; // VI_H_SYNC
		case 8: data = (mHsyncLeap[0] & 0xfff) | (mHsyncLeap[1] & 0xfff) << 16;     // VI_H_SYNC_LEAP
		case 9: data = (mHend & 0x3ff) | (mHstart & 0x3ff) << 16;                   // VI_H_VIDEO
		case 10: data = (mVend & 0x3ff) | (mVstart & 0x3ff) << 16;                  // VI_V_VIDEO
		case 11: data = (mColorBurstEnd & 0x3ff) | (mColorBurstStart & 0x3ff) << 16; // VI_V_BURST
		case 12: data = (mXscale & 0xfff) | (mXsubpixel & 0xfff) << 16;             // VI_X_SCALE
		case 13: data = (mYscale & 0xfff) | (mYsubpixel & 0xfff) << 16;             // VI_Y_SCALE
		}
		return data;
	}

	public void WriteWord(uint32 addressIn, uint32 data)
	{
		let address = (addressIn & 0x3f) >> 2;

		switch (address)
		{
		case 0: // VI_CONTROL
			mColorDepth = data & 3;
			mGammaDither = (data >> 2 & 1) != 0;
			mGamma = (data >> 3 & 1) != 0;
			mDivot = (data >> 4 & 1) != 0;
			mReserved = (mReserved & ~(1U << 5)) | (data & (1 << 5));
			mSerrate = (data >> 6 & 1) != 0;
			mReserved = (mReserved & ~(1U << 7)) | (data & (1 << 7));
			mAntialias = data >> 8 & 3;
			mReserved = (mReserved & ~0xfc00U) | (data & 0xfc00);
		case 1: mDramAddress = data & 0xff'ffff;    // VI_DRAM_ADDRESS
		case 2: mWidth = data & 0xfff;              // VI_H_WIDTH
		case 3: mCoincidence = data & 0x3ff;        // VI_V_INTR
		case 4: mSys.mMi.Lower(.VI);                // VI_V_CURRENT_LINE
		case 5: // VI_TIMING
			mHsyncWidth = data & 0xff;
			mColorBurstWidth = data >> 8 & 0xff;
			mVsyncWidth = data >> 16 & 0xf;
			mColorBurstHsync = data >> 20 & 0x3ff;
		case 6: mHalfLinesPerField = data & 0x3ff;  // VI_V_TOTAL
		case 7: // VI_H_TOTAL
			mQuarterLineDuration = data & 0xfff;
			mLeapPattern = data >> 16 & 0x1f;
		case 8: // VI_H_SYNC_LEAP
			mHsyncLeap[0] = data & 0xfff;
			mHsyncLeap[1] = data >> 16 & 0xfff;
		case 9: // VI_H_VIDEO
			mHend = data & 0x3ff;
			mHstart = data >> 16 & 0x3ff;
		case 10: // VI_V_VIDEO
			mVend = data & 0x3ff;
			mVstart = data >> 16 & 0x3ff;
		case 11: // VI_V_BURST
			mColorBurstEnd = data & 0x3ff;
			mColorBurstStart = data >> 16 & 0x3ff;
		case 12: // VI_X_SCALE
			mXscale = data & 0xfff;
			mXsubpixel = data >> 16 & 0xfff;
		case 13: // VI_Y_SCALE
			mYscale = data & 0xfff;
			mYsubpixel = data >> 16 & 0xfff;
		}
	}
}
