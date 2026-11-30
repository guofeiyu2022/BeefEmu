// CPU port of the ParaLLEl-RDP renderer: command decoding, state tracking, triangle/span setup and the per-primitive
// rasterization loop. Derived from ParaLLEl-RDP (MIT license, Copyright (c) 2020 Themaister): rdp_device.cpp,
// rdp_renderer.cpp, shaders/span_setup.comp and the ubershader path. See ../../LICENSE-parallel-rdp.txt.
//
// The GPU renderer batches primitives and evaluates them per pixel (ubershader); here primitives are rasterized in
// submission order, scanline by scanline, with the same per-pixel arithmetic (1x resolution, no upscaling).
using System;

namespace BeefEmu.N64;

public class RdpRenderer
{
	// ---- RDRAM view (set by Rdp before each command list) ----
	uint32* mRam;
	uint8* mHidden;
	uint32 mRamMask32;   // word index mask
	uint32 mRamMask16;   // halfword index mask
	uint32 mRamMask8;    // byte index mask

	// ---- TMEM: one 4 KiB buffer, viewed as bytes and halfwords like the shaders do ----
	public uint32* mTmemWords;
	uint8* mTmem8;
	uint16* mTmem16;

	// ---- framebuffer state ----
	public uint32 mFbAddr, mFbWidth, mDepthAddr;
	public int32 mFbFmt = RdpC.Fb5551;
	uint32 mFbAddrIndex, mDepthAddrIndex;
	bool mFbAlias;

	// texture image
	uint32 mTexAddr, mTexWidth;
	int32 mTexSize, mTexFmt;

	// ---- tiles ----
	RdpTile[8] mTiles;

	// ---- constants ----
	uint32 mBlendColor, mFogColor, mEnvColor, mFillColor, mPrimColor;
	int32 mPrimDepth, mPrimDz;
	bool mUsePrimDepth;
	int32[6] mConvert;
	int32[3] mKeyWidth, mKeyCenter, mKeyScale;
	int32 mMinLevel, mPrimLodFrac;

	// ---- static rasterization / depth-blend state (as set by commands) ----
	int32 mStaticFlags;
	int32 mDither;
	int32[4] mCombRgb0, mCombAlpha0, mCombRgb1, mCombAlpha1;
	int32 mDbFlags, mCoverageMode, mZMode;
	int32[4] mBlend0, mBlend1;
	RdpScissor mScissor;

	// ---- scratch (preallocated: this runs inside the CPU fiber) ----
	RdpPrim* mPrim;
	RdpSpan* mSpans;       // one entry per scanline of the primitive (+1)
	const int SpanCap = 1100;

	// pixel pipeline state
	public RdpPixelState mPix;

	// ---- optional GPU backend (GpuRdp.bf) ----
	// the window frontend turns the GPU renderer on by default (falls back to the CPU renderer if Vulkan is unavailable)
	public static bool sGpuDefault;
	public static int32 sUpscale = 1; // GPU renderer internal resolution: 1, 2 or 4 (N64_UPSCALE, F7)
	public RdpGpu mGpu;
	public bool GpuActive => mGpu != null && mGpu.mReady;
	public String mGpuNote = new .() ~ delete _; // why the GPU renderer is not in use (shown in the window title)
	public bool mGpuCompare; // CPU renderer stays authoritative, the GPU result is only compared with it

	public static bool sTrace;
	public uint32 mPrimitiveCounter; // ParaLLEl's base_primitive_index + primitive index (noise seed)

	// ---- statistics ----
	public int64[64] mOpCounts;
	public int64 mTriangles, mRects, mPixelsShaded, mLoads;
	public int64[16] mUnsupported;
	public const int UnsupLoadTile4bpp = 0, UnsupYuvSize = 1, UnsupTile32NotRgba = 2, UnsupTlut32 = 3, UnsupSizeMix = 4,
		UnsupBlockInsane = 5, UnsupMultilineTlut = 6, UnsupLoadBlockVram = 7, UnsupBadPixelSize = 8, UnsupTwoKb = 9;

	public this()
	{
		mPrim = new RdpPrim();
		mSpans = new RdpSpan[SpanCap]*;
		mPix = new RdpPixelState();
		mTmemWords = new uint32[1024]*;
		mTmem8 = (uint8*)mTmemWords;
		mTmem16 = (uint16*)mTmemWords;
		Reset();
	}

	public ~this()
	{
		DisableGpu();
		delete mPrim;
		delete mSpans;
		delete mPix;
		delete mTmemWords;
	}

	public void Reset()
	{
		for (int i < 1024) mTmemWords[i] = 0;
		mFbAddr = 0; mFbWidth = 0; mDepthAddr = 0; mFbFmt = RdpC.Fb5551;
		mFbAddrIndex = 0; mDepthAddrIndex = 0; mFbAlias = false;
		mTexAddr = 0; mTexWidth = 0; mTexSize = 0; mTexFmt = 0;
		for (int i < 8) mTiles[i] = default;
		mBlendColor = 0; mFogColor = 0; mEnvColor = 0; mFillColor = 0; mPrimColor = 0;
		mPrimDepth = 0; mPrimDz = 0; mUsePrimDepth = false;
		for (int i < 6) mConvert[i] = 0;
		for (int i < 3) { mKeyWidth[i] = 0; mKeyCenter[i] = 0; mKeyScale[i] = 0; }
		mMinLevel = 0; mPrimLodFrac = 0;
		mStaticFlags = 0; mDither = 0;
		for (int i < 4) { mCombRgb0[i] = 0; mCombAlpha0[i] = 0; mCombRgb1[i] = 0; mCombAlpha1[i] = 0; mBlend0[i] = 0; mBlend1[i] = 0; }
		mDbFlags = 0; mCoverageMode = 0; mZMode = 0;
		mScissor = default;
		mPrimitiveCounter = 0;
		for (int i < 64) mOpCounts[i] = 0;
		for (int i < 16) mUnsupported[i] = 0;
		mTriangles = 0; mRects = 0; mPixelsShaded = 0; mLoads = 0;
	}

	// mode 1: GPU renders (CPU path unused), mode 2: both render and the GPU result is compared with the CPU's
	public bool EnableGpu(uint32* data, uint8* hidden, uint32 size, int32 mode)
	{
		DisableGpu();
		let gpu = new RdpGpu();
		if (!gpu.Init((uint8*)data, hidden, size, mode == 2, sUpscale))
		{
			RdpGpu.Log(scope $"GPU RDP unavailable, using the CPU renderer: {gpu.mError}");
			mGpuNote.Set("CPU RDP, GPU unavailable");
			delete gpu;
			return false;
		}
		mGpuNote.Clear();
		gpu.SetCpuTmem(mTmemWords);
		mGpu = gpu;
		mGpuCompare = mode == 2;
		RdpGpu.Log(mGpuCompare ? "GPU RDP: compare mode (CPU output is shown, differences are reported)" : "GPU RDP enabled");
		Console.Out.Flush();
		return true;
	}

	// short text for the window title
	public void GpuLabel(String label)
	{
		if (mGpu == null) label.Append(mGpuNote.IsEmpty ? "CPU RDP" : mGpuNote);
		else if (!mGpu.mReady) label.Append("CPU RDP, GPU failed");
		else if (mGpuCompare) label.Append("GPU RDP (compare)");
		else if (mGpu.Scale > 1) label.AppendF("GPU RDP {}x", mGpu.Scale);
		else label.Append("GPU RDP");
	}

	public void DisableGpu()
	{
		if (mGpu == null) return;
		mGpu.ResolvePending();
		mGpuNote.Clear();
		mGpu.Report();
		delete mGpu;
		mGpu = null;
	}

	// Bind the host RDRAM memory (Rdram.Data etc.)
	public void SetRdram(uint32* data, uint8* hidden, uint32 size)
	{
		mRam = data;
		mHidden = hidden;
		mRamMask8 = size - 1;
		mRamMask16 = (size - 1) >> 1;
		mRamMask32 = (size - 1) >> 2;
	}

	// ---------------------------------------------------------------------------------------------------------
	// RDRAM accessors with the shader's index conventions (logical big-endian byte / halfword / word indices)
	// ---------------------------------------------------------------------------------------------------------
	[Inline] public uint32 Vram8(uint32 index)
	{
		let i = index & mRamMask8;
		return (mRam[i >> 2] >> (24 - 8 * (int32)(i & 3))) & 0xff;
	}

	[Inline] public void SetVram8(uint32 index, uint32 value)
	{
		let i = index & mRamMask8;
		let shift = 24 - 8 * (int32)(i & 3);
		mRam[i >> 2] = (mRam[i >> 2] & ~(0xffU << shift)) | ((value & 0xff) << shift);
	}

	[Inline] public uint32 Vram16(uint32 index)
	{
		let i = index & mRamMask16;
		return (mRam[i >> 1] >> (16 - 16 * (int32)(i & 1))) & 0xffff;
	}

	[Inline] public void SetVram16(uint32 index, uint32 value)
	{
		let i = index & mRamMask16;
		let shift = 16 - 16 * (int32)(i & 1);
		mRam[i >> 1] = (mRam[i >> 1] & ~(0xffffU << shift)) | ((value & 0xffff) << shift);
	}

	[Inline] public uint32 Vram32(uint32 index) => mRam[index & mRamMask32];
	[Inline] public void SetVram32(uint32 index, uint32 value) { mRam[index & mRamMask32] = value; }

	// ---------------------------------------------------------------------------------------------------------
	// Command decoding (rdp_device.cpp)
	// ---------------------------------------------------------------------------------------------------------
	public static readonly uint8[64] sCommandLength = .(
		1, 1, 1, 1, 1, 1, 1, 1, 4, 6, 12, 14, 12, 14, 20, 22,
		1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
		1, 1, 1, 1, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
		1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1);

	// words: 2 uint32 per 64-bit command word (high word first); op = opcode (0..63)
	public void Execute(uint32* words, uint32 op)
	{
		mOpCounts[(int)op]++;
		switch (op)
		{
		case 0x08: TriangleOp(words, false, false, false);
		case 0x09: TriangleOp(words, false, false, true);
		case 0x0a: TriangleOp(words, false, true, false);
		case 0x0b: TriangleOp(words, false, true, true);
		case 0x0c: TriangleOp(words, true, false, false);
		case 0x0d: TriangleOp(words, true, false, true);
		case 0x0e: TriangleOp(words, true, true, false);
		case 0x0f: TriangleOp(words, true, true, true);
		case 0x24: TextureRectangle(words, false);
		case 0x25: TextureRectangle(words, true);
		case 0x29: if (GpuActive) { mGpu.FlushQueues(); if (mGpu.ResolveAtSyncFull) mGpu.ResolvePending(); } // zero copy: the batches finish in the background // Sync_Full: flush and wait (the DP interrupt follows)
		case 0x2a: SetKeyGb(words);
		case 0x2b: SetKeyR(words);
		case 0x2c: SetConvert(words);
		case 0x2d: SetScissor(words);
		case 0x2e: SetPrimDepth(words);
		case 0x2f: SetOtherModes(words);
		case 0x30: LoadTileCmd(words, 1);
		case 0x32: SetTileSize(words);
		case 0x33: LoadTileCmd(words, 2);
		case 0x34: LoadTileCmd(words, 0);
		case 0x35: SetTile(words);
		case 0x36: FillRectangle(words);
		case 0x37: mFillColor = words[1];
		case 0x38: mFogColor = words[1];
		case 0x39: mBlendColor = words[1];
		case 0x3a:
			mMinLevel = (int32)((words[0] >> 8) & 31);
			mPrimLodFrac = (int32)(words[0] & 0xff);
			mPrimColor = words[1];
		case 0x3b: mEnvColor = words[1];
		case 0x3c: SetCombine(words);
		case 0x3d: SetTextureImage(words);
		case 0x3e: SetDepthFramebuffer(words[1] & 0xffffff);
		case 0x3f: SetColorImage(words);
		default:
		}
	}

	void TriangleOp(uint32* w, bool shade, bool texture, bool zbuf)
	{
		// the triangle command: 8 edge words, then shade (16), texture (16), z (8) words
		RdpTriSetup setup = default;
		RdpAttr attr = default;
		DecodeTriangleSetup(ref setup, w);
		int32 off = 8;
		if (shade) { DecodeRgba(ref attr, w + off); off += 16; }
		if (texture) { DecodeTex(ref attr, w + off); off += 16; }
		if (zbuf) { DecodeZ(ref attr, w + off); }
		mTriangles++;
		DrawPrimitive(ref setup, ref attr);
	}

	void DecodeTriangleSetup(ref RdpTriSetup setup, uint32* w)
	{
		bool copyCycle = (mStaticFlags & RdpC.RCopy) != 0;
		bool flip = (w[0] & 0x800000) != 0;
		bool signDxhdy = (w[5] & 0x80000000) != 0;
		bool doOffset = flip == signDxhdy;

		setup.flags = 0;
		if (flip) setup.flags |= RdpC.TriFlip;
		if (doOffset) setup.flags |= RdpC.TriDoOffset;
		if (copyCycle) setup.flags |= RdpC.TriSkipXfrac;

		setup.tile = (int32)((w[0] >> 16) & 63);
		setup.yl = RdpC.Sext((int32)w[0], 14);
		setup.ym = RdpC.Sext((int32)(w[1] >> 16), 14);
		setup.yh = RdpC.Sext((int32)w[1], 14);

		setup.xl = RdpC.Sext((int32)w[2], 28) >> 1;
		setup.xh = RdpC.Sext((int32)w[4], 28) >> 1;
		setup.xm = RdpC.Sext((int32)w[6], 28) >> 1;
		setup.dxldy = RdpC.Sext((int32)(w[3] >> 2), 28) >> 1;
		setup.dxhdy = RdpC.Sext((int32)(w[5] >> 2), 28) >> 1;
		setup.dxmdy = RdpC.Sext((int32)(w[7] >> 2), 28) >> 1;
	}

	static void DecodeTex(ref RdpAttr attr, uint32* w)
	{
		// stzw layout: s, t, z, w
		attr.stzw[0] = (int32)((w[0] & 0xffff0000U) | ((w[4] >> 16) & 0xffff));
		attr.stzw[1] = (int32)(((w[0] << 16) & 0xffff0000U) | (w[4] & 0xffff));
		attr.stzw[3] = (int32)((w[1] & 0xffff0000U) | ((w[5] >> 16) & 0xffff));

		attr.dstzwDx[0] = (int32)((w[2] & 0xffff0000U) | ((w[6] >> 16) & 0xffff));
		attr.dstzwDx[1] = (int32)(((w[2] << 16) & 0xffff0000U) | (w[6] & 0xffff));
		attr.dstzwDx[3] = (int32)((w[3] & 0xffff0000U) | ((w[7] >> 16) & 0xffff));

		attr.dstzwDe[0] = (int32)((w[8] & 0xffff0000U) | ((w[12] >> 16) & 0xffff));
		attr.dstzwDe[1] = (int32)(((w[8] << 16) & 0xffff0000U) | (w[12] & 0xffff));
		attr.dstzwDe[3] = (int32)((w[9] & 0xffff0000U) | ((w[13] >> 16) & 0xffff));

		attr.dstzwDy[0] = (int32)((w[10] & 0xffff0000U) | ((w[14] >> 16) & 0xffff));
		attr.dstzwDy[1] = (int32)(((w[10] << 16) & 0xffff0000U) | (w[14] & 0xffff));
		attr.dstzwDy[3] = (int32)((w[11] & 0xffff0000U) | ((w[15] >> 16) & 0xffff));
	}

	static void DecodeRgba(ref RdpAttr attr, uint32* w)
	{
		attr.rgba[0] = (int32)((w[0] & 0xffff0000U) | ((w[4] >> 16) & 0xffff));
		attr.rgba[1] = (int32)((w[0] << 16) | (w[4] & 0xffff));
		attr.rgba[2] = (int32)((w[1] & 0xffff0000U) | ((w[5] >> 16) & 0xffff));
		attr.rgba[3] = (int32)((w[1] << 16) | (w[5] & 0xffff));

		attr.drgbaDx[0] = (int32)((w[2] & 0xffff0000U) | ((w[6] >> 16) & 0xffff));
		attr.drgbaDx[1] = (int32)((w[2] << 16) | (w[6] & 0xffff));
		attr.drgbaDx[2] = (int32)((w[3] & 0xffff0000U) | ((w[7] >> 16) & 0xffff));
		attr.drgbaDx[3] = (int32)((w[3] << 16) | (w[7] & 0xffff));

		attr.drgbaDe[0] = (int32)((w[8] & 0xffff0000U) | ((w[12] >> 16) & 0xffff));
		attr.drgbaDe[1] = (int32)((w[8] << 16) | (w[12] & 0xffff));
		attr.drgbaDe[2] = (int32)((w[9] & 0xffff0000U) | ((w[13] >> 16) & 0xffff));
		attr.drgbaDe[3] = (int32)((w[9] << 16) | (w[13] & 0xffff));

		attr.drgbaDy[0] = (int32)((w[10] & 0xffff0000U) | ((w[14] >> 16) & 0xffff));
		attr.drgbaDy[1] = (int32)((w[10] << 16) | (w[14] & 0xffff));
		attr.drgbaDy[2] = (int32)((w[11] & 0xffff0000U) | ((w[15] >> 16) & 0xffff));
		attr.drgbaDy[3] = (int32)((w[11] << 16) | (w[15] & 0xffff));
	}

	static void DecodeZ(ref RdpAttr attr, uint32* w)
	{
		attr.stzw[2] = (int32)w[0];
		attr.dstzwDx[2] = (int32)w[1];
		attr.dstzwDe[2] = (int32)w[2];
		attr.dstzwDy[2] = (int32)w[3];
	}

	void SetColorImage(uint32* w)
	{
		uint32 fmt = (w[0] >> 21) & 7;
		uint32 size = (w[0] >> 19) & 3;
		uint32 width = (w[0] & 1023) + 1;
		uint32 addr = w[1] & 0xffffff;

		int32 fbfmt;
		switch (size)
		{
		case 0: fbfmt = RdpC.FbI4;
		case 1: fbfmt = RdpC.FbI8;
		case 2: fbfmt = fmt != 0 ? RdpC.FbIa88 : RdpC.Fb5551;
		default: fbfmt = RdpC.Fb8888;
		}
		if (GpuActive) mGpu.ColorFramebuffer(addr, width, fbfmt);
		mFbAddr = addr;
		mFbWidth = width;
		mFbFmt = fbfmt;
		UpdateFbIndices();
	}

	void SetDepthFramebuffer(uint32 addr)
	{
		if (GpuActive) mGpu.DepthFramebuffer(addr);
		mDepthAddr = addr;
		UpdateFbIndices();
	}

	void UpdateFbIndices()
	{
		switch (mFbFmt)
		{
		case RdpC.FbI4, RdpC.FbI8: mFbAddrIndex = mFbAddr;
		case RdpC.Fb5551, RdpC.FbIa88: mFbAddrIndex = mFbAddr >> 1;
		default: mFbAddrIndex = mFbAddr >> 2;
		}
		mDepthAddrIndex = mDepthAddr >> 1;
		mFbAlias = mFbAddr == mDepthAddr;
	}

	void SetScissor(uint32* w)
	{
		mScissor.xlo = (int32)((w[0] >> 12) & 0xfff);
		mScissor.xhi = (int32)((w[1] >> 12) & 0xfff);
		mScissor.ylo = (int32)((w[0] >> 0) & 0xfff);
		mScissor.yhi = (int32)((w[1] >> 0) & 0xfff);
		Mask(ref mStaticFlags, (w[1] & (1 << 25)) != 0, RdpC.RInterlaceField);
		Mask(ref mStaticFlags, (w[1] & (1 << 24)) != 0, RdpC.RInterlaceKeepOdd);
	}

	[Inline] static void Mask(ref int32 flags, bool cond, int32 mask)
	{
		flags &= ~mask;
		if (cond) flags |= mask;
	}

	void SetOtherModes(uint32* w)
	{
		Mask(ref mStaticFlags, (w[0] & (1 << 19)) != 0, RdpC.RPerspective);
		Mask(ref mStaticFlags, (w[0] & (1 << 18)) != 0, RdpC.RDetailLod);
		Mask(ref mStaticFlags, (w[0] & (1 << 17)) != 0, RdpC.RSharpenLod);
		Mask(ref mStaticFlags, (w[0] & (1 << 16)) != 0, RdpC.RTexLod);
		Mask(ref mStaticFlags, (w[0] & (1 << 15)) != 0, RdpC.RTlut);
		Mask(ref mStaticFlags, (w[0] & (1 << 14)) != 0, RdpC.RTlutType);
		Mask(ref mStaticFlags, (w[0] & (1 << 13)) != 0, RdpC.RSampleQuad);
		Mask(ref mStaticFlags, (w[0] & (1 << 12)) != 0, RdpC.RMidTexel);
		Mask(ref mStaticFlags, (w[0] & (1 << 11)) != 0, RdpC.RBilerp0);
		Mask(ref mStaticFlags, (w[0] & (1 << 10)) != 0, RdpC.RBilerp1);
		Mask(ref mStaticFlags, (w[0] & (1 << 9)) != 0, RdpC.RConvertOne);
		Mask(ref mDbFlags, (w[1] & (1 << 14)) != 0, RdpC.DbForceBlend);
		Mask(ref mStaticFlags, (w[1] & (1 << 13)) != 0, RdpC.RAlphaCvgSelect);
		Mask(ref mStaticFlags, (w[1] & (1 << 12)) != 0, RdpC.RCvgTimesAlpha);
		Mask(ref mDbFlags, (w[1] & (1 << 7)) != 0, RdpC.DbColorOnCoverage);
		Mask(ref mDbFlags, (w[1] & (1 << 6)) != 0, RdpC.DbImageRead);
		Mask(ref mDbFlags, (w[1] & (1 << 5)) != 0, RdpC.DbDepthUpdate);
		Mask(ref mDbFlags, (w[1] & (1 << 4)) != 0, RdpC.DbDepthTest);
		Mask(ref mStaticFlags, (w[1] & (1 << 3)) != 0, RdpC.RAa);
		Mask(ref mDbFlags, (w[1] & (1 << 3)) != 0, RdpC.DbAa);

		Mask(ref mStaticFlags, (w[1] & (1 << 1)) != 0, RdpC.RAlphaTestDither);
		Mask(ref mStaticFlags, (w[1] & (1 << 0)) != 0, RdpC.RAlphaTest);
		mDither = (int32)((w[0] >> 4) & 0x0f);
		Mask(ref mDbFlags, (mDither >> 2) != 3, RdpC.DbDitherEnable);
		mCoverageMode = (int32)((w[1] >> 8) & 3);
		mZMode = (int32)((w[1] >> 10) & 3);

		mStaticFlags &= ~(RdpC.RMultiCycle | RdpC.RFill | RdpC.RCopy);
		mDbFlags &= ~RdpC.DbMultiCycle;

		switch ((w[0] >> 20) & 3)
		{
		case 1: // 2 cycle
			mStaticFlags |= RdpC.RMultiCycle;
			mDbFlags |= RdpC.DbMultiCycle;
		case 3: mStaticFlags |= RdpC.RFill;
		case 2: mStaticFlags |= RdpC.RCopy;
		default:
		}

		mBlend0[0] = (int32)((w[1] >> 30) & 3);
		mBlend1[0] = (int32)((w[1] >> 28) & 3);
		mBlend0[1] = (int32)((w[1] >> 26) & 3);
		mBlend1[1] = (int32)((w[1] >> 24) & 3);
		mBlend0[2] = (int32)((w[1] >> 22) & 3);
		mBlend1[2] = (int32)((w[1] >> 20) & 3);
		mBlend0[3] = (int32)((w[1] >> 18) & 3);
		mBlend1[3] = (int32)((w[1] >> 16) & 3);

		mUsePrimDepth = (w[1] & (1 << 2)) != 0;
	}

	void SetTextureImage(uint32* w)
	{
		mTexFmt = (int32)((w[0] >> 21) & 7);
		mTexSize = (int32)((w[0] >> 19) & 3);
		mTexWidth = (w[0] & 0x3ff) + 1;
		mTexAddr = w[1] & 0x00ffffff;
	}

	void SetTile(uint32* w)
	{
		uint32 tile = (w[1] >> 24) & 7;
		RdpTile info = mTiles[(int)tile]; // keeps the size fields
		info.offset = ((w[0] >> 0) & 511) << 3;
		info.stride = ((w[0] >> 9) & 511) << 3;
		info.size = (int32)((w[0] >> 19) & 3);
		info.fmt = (int32)((w[0] >> 21) & 7);
		info.palette = (int32)((w[1] >> 20) & 15);
		info.shiftS = (int32)((w[1] >> 0) & 15);
		info.maskS = (int32)((w[1] >> 4) & 15);
		info.shiftT = (int32)((w[1] >> 10) & 15);
		info.maskT = (int32)((w[1] >> 14) & 15);

		int32 flags = 0;
		if ((w[1] & (1 << 8)) != 0) flags |= RdpC.TileMirrorS;
		if ((w[1] & (1 << 9)) != 0) flags |= RdpC.TileClampS;
		if ((w[1] & (1 << 18)) != 0) flags |= RdpC.TileMirrorT;
		if ((w[1] & (1 << 19)) != 0) flags |= RdpC.TileClampT;

		if (info.maskS > 10) info.maskS = 10;
		else if (info.maskS == 0) flags |= RdpC.TileClampS;

		if (info.maskT > 10) info.maskT = 10;
		else if (info.maskT == 0) flags |= RdpC.TileClampT;

		info.flags = flags;
		mTiles[(int)tile] = info;
	}

	void SetTileSize(uint32* w)
	{
		uint32 tile = (w[1] >> 24) & 7;
		mTiles[(int)tile].slo = (w[0] >> 12) & 0xfff;
		mTiles[(int)tile].shi = (w[1] >> 12) & 0xfff;
		mTiles[(int)tile].tlo = (w[0] >> 0) & 0xfff;
		mTiles[(int)tile].thi = (w[1] >> 0) & 0xfff;
	}

	void SetCombine(uint32* w)
	{
		mCombRgb0[0] = (int32)((w[0] >> 20) & 0xf);   // muladd
		mCombRgb0[2] = (int32)((w[0] >> 15) & 0x1f);  // mul
		mCombRgb0[1] = (int32)((w[1] >> 28) & 0xf);   // mulsub
		mCombRgb0[3] = (int32)((w[1] >> 15) & 0x7);   // add

		mCombAlpha0[0] = (int32)((w[0] >> 12) & 0x7);
		mCombAlpha0[1] = (int32)((w[1] >> 12) & 0x7);
		mCombAlpha0[2] = (int32)((w[0] >> 9) & 0x7);
		mCombAlpha0[3] = (int32)((w[1] >> 9) & 0x7);

		mCombRgb1[0] = (int32)((w[0] >> 5) & 0xf);
		mCombRgb1[2] = (int32)((w[0] >> 0) & 0x1f);
		mCombRgb1[1] = (int32)((w[1] >> 24) & 0xf);
		mCombRgb1[3] = (int32)((w[1] >> 6) & 0x7);

		mCombAlpha1[0] = (int32)((w[1] >> 21) & 0x7);
		mCombAlpha1[1] = (int32)((w[1] >> 3) & 0x7);
		mCombAlpha1[2] = (int32)((w[1] >> 18) & 0x7);
		mCombAlpha1[3] = (int32)((w[1] >> 0) & 0x7);
	}

	void SetPrimDepth(uint32* w)
	{
		mPrimDepth = (int32)((w[1] >> 16) & 0x7fff) << 16;
		mPrimDz = (int32)(w[1] & 0xffff);
	}

	void SetConvert(uint32* w)
	{
		uint64 merged = ((uint64)w[0] << 32) | w[1];
		int32 k5 = (int32)((merged >> 0) & 0x1ff);
		int32 k4 = (int32)((merged >> 9) & 0x1ff);
		int32 k3 = (int32)((merged >> 18) & 0x1ff);
		int32 k2 = (int32)((merged >> 27) & 0x1ff);
		int32 k1 = (int32)((merged >> 36) & 0x1ff);
		int32 k0 = (int32)((merged >> 45) & 0x1ff);
		mConvert[0] = 2 * RdpC.Sext(k0, 9) + 1;
		mConvert[1] = 2 * RdpC.Sext(k1, 9) + 1;
		mConvert[2] = 2 * RdpC.Sext(k2, 9) + 1;
		mConvert[3] = 2 * RdpC.Sext(k3, 9) + 1;
		mConvert[4] = k4;
		mConvert[5] = k5;
	}

	void SetKeyGb(uint32* w)
	{
		mKeyWidth[1] = (int32)((w[0] >> 12) & 0xfff);
		mKeyWidth[2] = (int32)((w[0] >> 0) & 0xfff);
		mKeyCenter[1] = (int32)((w[1] >> 24) & 0xff);
		mKeyScale[1] = (int32)((w[1] >> 16) & 0xff);
		mKeyCenter[2] = (int32)((w[1] >> 8) & 0xff);
		mKeyScale[2] = (int32)((w[1] >> 0) & 0xff);
	}

	void SetKeyR(uint32* w)
	{
		mKeyWidth[0] = (int32)((w[1] >> 16) & 0xfff);
		mKeyCenter[0] = (int32)((w[1] >> 8) & 0xff);
		mKeyScale[0] = (int32)((w[1] >> 0) & 0xff);
	}

	void FillRectangle(uint32* w)
	{
		int32 xl = (int32)((w[0] >> 12) & 0xfff);
		int32 yl = (int32)((w[0] >> 0) & 0xfff);
		int32 xh = (int32)((w[1] >> 12) & 0xfff);
		int32 yh = (int32)((w[1] >> 0) & 0xfff);

		if ((mStaticFlags & (RdpC.RCopy | RdpC.RFill)) != 0)
			yl |= 3;

		RdpTriSetup setup = default;
		RdpAttr attr = default;
		setup.xh = xh << 13;
		setup.xl = xl << 13;
		setup.xm = xl << 13;
		setup.ym = yl;
		setup.yl = yl;
		setup.yh = yh;
		setup.flags = RdpC.TriFlip | RdpC.TriDisableUpscaling;
		mRects++;
		DrawPrimitive(ref setup, ref attr);
	}

	void TextureRectangle(uint32* w, bool flipped)
	{
		int32 xl = (int32)((w[0] >> 12) & 0xfff);
		int32 yl = (int32)((w[0] >> 0) & 0xfff);
		int32 xh = (int32)((w[1] >> 12) & 0xfff);
		int32 yh = (int32)((w[1] >> 0) & 0xfff);
		int32 tile = (int32)((w[1] >> 24) & 0x7);

		int32 s = (int32)((w[2] >> 16) & 0xffff);
		int32 t = (int32)((w[2] >> 0) & 0xffff);
		int32 dsdx = RdpC.Sext((int32)((w[3] >> 16) & 0xffff), 16);
		int32 dtdy = RdpC.Sext((int32)((w[3] >> 0) & 0xffff), 16);

		if ((mStaticFlags & (RdpC.RCopy | RdpC.RFill)) != 0)
			yl |= 3;

		RdpTriSetup setup = default;
		RdpAttr attr = default;

		setup.xh = xh << 13;
		setup.xl = xl << 13;
		setup.xm = xl << 13;
		setup.ym = yl;
		setup.yl = yl;
		setup.yh = yh;
		// Texture rectangles are drawn at native resolution (ParaLLEl-RDP's native_resolution_tex_rect quirk): upscaled, the sub-pixel
		// texture stepping of sprites and text produced horizontal lines (StarCraft 64); triangles still render at the full resolution.
		setup.flags = RdpC.TriFlip | RdpC.TriDisableUpscaling;
		setup.tile = tile;

		attr.stzw[0] = s << 16;
		attr.stzw[1] = t << 16;
		if (!flipped)
		{
			attr.dstzwDx[0] = dsdx << 11;
			attr.dstzwDe[1] = dtdy << 11;
			attr.dstzwDy[1] = dtdy << 11;
		}
		else
		{
			setup.flags |= RdpC.TriDisableUpscaling;
			attr.dstzwDx[1] = dtdy << 11;
			attr.dstzwDe[0] = dsdx << 11;
			attr.dstzwDy[0] = dsdx << 11;
		}

		if ((mStaticFlags & RdpC.RCopy) != 0)
			setup.flags |= RdpC.TriSkipXfrac;

		mRects++;
		if (sTrace)
		{
			let ti = ref mTiles[tile];
			Console.WriteLine($"texrect ({xh / 4.0:F1},{yh / 4.0:F1})-({xl / 4.0:F1},{yl / 4.0:F1}) tile {tile} fmt={ti.fmt} size={ti.size} pal={ti.palette} off={ti.offset:X} stride={ti.stride} sz=({ti.slo},{ti.tlo})-({ti.shi},{ti.thi}) mask={ti.maskS},{ti.maskT} fl={ti.flags} s={s} t={t} dsdx={dsdx} flags={mStaticFlags:X} dither={mDither} comb0={mCombRgb0[0]},{mCombRgb0[1]},{mCombRgb0[2]},{mCombRgb0[3]} a={mCombAlpha0[0]},{mCombAlpha0[1]},{mCombAlpha0[2]},{mCombAlpha0[3]} comb1={mCombRgb1[0]},{mCombRgb1[1]},{mCombRgb1[2]},{mCombRgb1[3]} a={mCombAlpha1[0]},{mCombAlpha1[1]},{mCombAlpha1[2]},{mCombAlpha1[3]} fb={mFbAddr:X}/{mFbWidth}/{mFbFmt} db={mDbFlags:X} blend={mBlend0[0]}{mBlend0[1]}{mBlend0[2]}{mBlend0[3]},{mBlend1[0]}{mBlend1[1]}{mBlend1[2]}{mBlend1[3]} prim={mPrimColor:X8} env={mEnvColor:X8}");
		}
		DrawPrimitive(ref setup, ref attr);
	}
}
