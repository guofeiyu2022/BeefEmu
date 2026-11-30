// Data structures and constants of the RDP renderer.
// Derived from ParaLLEl-RDP (MIT license, Copyright (c) 2020 Themaister): rdp_data_structures.hpp, rdp_common.hpp and
// shaders/data_structures.h. See ../../LICENSE-parallel-rdp.txt.
using System;

namespace BeefEmu.N64;

struct RdpIv4
{
	public int32 x, y, z, w;
	public this() { x = 0; y = 0; z = 0; w = 0; }
	public this(int32 x, int32 y, int32 z, int32 w) { this.x = x; this.y = y; this.z = z; this.w = w; }
}

struct RdpTile
{
	public uint32 slo, shi, tlo, thi;
	public uint32 offset, stride;
	public int32 fmt, size, palette, maskS, shiftS, maskT, shiftT, flags;
}

struct RdpTriSetup
{
	public int32 xh, xm, xl;
	public int32 yh, ym, yl;      // 16 bit signed in the original
	public int32 dxhdy, dxmdy, dxldy;
	public int32 flags;
	public int32 tile;
}

struct RdpAttr
{
	public int32[4] rgba, drgbaDx, drgbaDe, drgbaDy;
	public int32[4] stzw, dstzwDx, dstzwDe, dstzwDy;
}

struct RdpCombConst
{
	public int32[4] muladd, mulsub, mul, add;
}

struct RdpDerived
{
	public RdpCombConst[2] c;
	public int32[4] fog, blend;
	public uint32 fillColor;
	public int32 dz, dzCompressed, minLod;
	public int32[4] factors;
}

struct RdpSpan
{
	public int32[4] rgba, stzw;
	public int32[4] xleft, xright;
	public int32 interpBaseX, startX, endX, lodLength, validLine;
	public int32 fullLo, fullHi; // pixels in [fullLo, fullHi] have all 8 coverage samples inside the span
}

struct RdpScissor
{
	public int32 xlo, ylo, xhi, yhi;
}

// Per-primitive, immutable state (the "static", "depth-blend" and "derived" state of the original)
struct RdpPrim
{
	public RdpTriSetup setup;
	public RdpAttr attr;
	public RdpDerived derived;
	public RdpScissor scissor;
	public int32 staticFlags, dither;
	public int32[4] combRgb0, combAlpha0, combRgb1, combAlpha1;
	public int32 dbFlags, coverageMode, zMode;
	public int32[4] blend0, blend1;
	public uint32 primIndex;
	public RdpTile[8] tiles;
	// derived once per primitive (RdpShadeFast.bf)
	public bool needShade, needSt, needZ, needDepthLoad;
	public uint8[32] sel;
}

struct RdpUpload
{
	public int32 width, height;
	public float minTMod, maxTMod;
	public int32 vramAddr, vramWidth, vramSize, vramEffectiveWidth;
	public int32 tmemOffset, tmemStrideWords, tmemSize, tmemFmt;
	public int32 mode;
	public float invTmemStrideWords;
	public int32 dxt;
}

struct RdpLoadInfo
{
	public uint32 texAddr, texWidth;
	public int32 fmt, size;
	public int32 slo, shi, tlo, thi;
	public int32 mode; // 0 tile, 1 tlut, 2 block
}

static class RdpC
{
	// TriangleSetupFlagBits
	public const int32 TriFlip = 1 << 0;
	public const int32 TriDoOffset = 1 << 1;
	public const int32 TriSkipXfrac = 1 << 2;
	public const int32 TriInterlaceField = 1 << 3;
	public const int32 TriInterlaceKeepOdd = 1 << 4;
	public const int32 TriDisableUpscaling = 1 << 5;
	public const int32 TriNativeLod = 1 << 6;
	public const int32 TriFillCopyRaster = 1 << 7;

	// StaticRasterizationFlagBits
	public const int32 RInterlaceField = 1 << 0;
	public const int32 RInterlaceKeepOdd = 1 << 1;
	public const int32 RAa = 1 << 2;
	public const int32 RPerspective = 1 << 3;
	public const int32 RTlut = 1 << 4;
	public const int32 RTlutType = 1 << 5;
	public const int32 RCvgTimesAlpha = 1 << 6;
	public const int32 RAlphaCvgSelect = 1 << 7;
	public const int32 RMultiCycle = 1 << 8;
	public const int32 RTexLod = 1 << 9;
	public const int32 RSharpenLod = 1 << 10;
	public const int32 RDetailLod = 1 << 11;
	public const int32 RFill = 1 << 12;
	public const int32 RCopy = 1 << 13;
	public const int32 RSampleQuad = 1 << 14;
	public const int32 RAlphaTest = 1 << 15;
	public const int32 RAlphaTestDither = 1 << 16;
	public const int32 RMidTexel = 1 << 17;
	public const int32 RUsesTexel0 = 1 << 18;
	public const int32 RUsesTexel1 = 1 << 19;
	public const int32 RUsesLod = 1 << 20;
	public const int32 RUsesPipelinedTexel1 = 1 << 21;
	public const int32 RConvertOne = 1 << 22;
	public const int32 RBilerp0 = 1 << 23;
	public const int32 RBilerp1 = 1 << 24;
	public const int32 RNeedNoiseDual = 1 << 25;
	public const int32 RNeedNoise = 1 << 28;
	public const int32 RStaticTexFormat = 1 << 29;

	// DepthBlendFlagBits
	public const int32 DbDepthTest = 1 << 0;
	public const int32 DbDepthUpdate = 1 << 1;
	public const int32 DbForceBlend = 1 << 3;
	public const int32 DbImageRead = 1 << 4;
	public const int32 DbColorOnCoverage = 1 << 5;
	public const int32 DbMultiCycle = 1 << 6;
	public const int32 DbAa = 1 << 7;
	public const int32 DbDitherEnable = 1 << 8;

	// TileInfoFlagBits
	public const int32 TileClampS = 1 << 0;
	public const int32 TileMirrorS = 1 << 1;
	public const int32 TileClampT = 1 << 2;
	public const int32 TileMirrorT = 1 << 3;

	// framebuffer formats (fb_formats.h)
	public const int32 FbI4 = 0;
	public const int32 FbI8 = 1;
	public const int32 Fb5551 = 2;
	public const int32 FbIa88 = 3;
	public const int32 Fb8888 = 4;

	public const int32 CoverageFill = 0x40;
	public const int32 CoverageCopy = 0x20;

	// bit helpers (GLSL semantics)
	[Inline] public static int32 FindMsb(int32 value)
	{
		var v = value;
		if (v < 0) v = ~v;
		if (v == 0) return -1;
		var u = (uint32)v;
		int32 r = 0;
		if (u >= 0x10000) { u >>= 16; r += 16; }
		if (u >= 0x100) { u >>= 8; r += 8; }
		if (u >= 0x10) { u >>= 4; r += 4; }
		if (u >= 0x4) { u >>= 2; r += 2; }
		if (u >= 0x2) { r += 1; }
		return r;
	}

	[Inline] public static int32 FindLsb(int32 value)
	{
		if (value == 0) return -1;
		var u = (uint32)value;
		int32 r = 0;
		if ((u & 0xffff) == 0) { u >>= 16; r += 16; }
		if ((u & 0xff) == 0) { u >>= 8; r += 8; }
		if ((u & 0xf) == 0) { u >>= 4; r += 4; }
		if ((u & 0x3) == 0) { u >>= 2; r += 2; }
		if ((u & 0x1) == 0) { r += 1; }
		return r;
	}

	[Inline] public static int32 BitCount(int32 value)
	{
		var u = (uint32)value;
		u = u - ((u >> 1) & 0x55555555);
		u = (u & 0x33333333) + ((u >> 2) & 0x33333333);
		u = (u + (u >> 4)) & 0x0f0f0f0f;
		return (int32)((u * 0x01010101) >> 24);
	}

	// bitfieldExtract(v, 0, bits): sign extend the low bits
	[Inline] public static int32 Sext(int32 v, int32 bits)
	{
		let s = 32 - bits;
		return (v << s) >> s;
	}

	[Inline] public static int32 Min(int32 a, int32 b) => a < b ? a : b;
	[Inline] public static int32 Max(int32 a, int32 b) => a > b ? a : b;
	[Inline] public static int32 Clamp(int32 v, int32 lo, int32 hi) => v < lo ? lo : (v > hi ? hi : v);

	// clamping.h
	[Inline] public static int32 Clamp9(int32 color)
	{
		return Clamp(Sext(color - 0x80, 9) + 0x80, 0, 0xff);
	}

	// Returns 18-bit UNORM depth.
	[Inline] public static int32 ClampZ(int32 zIn)
	{
		var z = zIn;
		z -= (1 << 17);
		z <<= (31 - 18);
		z >>= (31 - 18);
		z += (1 << 17);
		return Clamp(z, 0, 0x3ffff);
	}

	// z_encode.h
	[Inline] public static int32 ZDecompress(int32 zc)
	{
		int32 exponent = zc >> 11;
		int32 mantissa = zc & 0x7ff;
		int32 shift = Max(6 - exponent, 0);
		int32 b = 0x40000 - (0x40000 >> exponent);
		return (mantissa << shift) + b;
	}

	[Inline] public static int32 ZCompress(int32 z)
	{
		int32 invZ = Max(0x3ffff - z, 1);
		int32 exponent = 17 - FindMsb(invZ);
		exponent = Clamp(exponent, 0, 7);
		int32 shift = Max(6 - exponent, 0);
		int32 mantissa = (z >> shift) & 0x7ff;
		return (exponent << 11) + mantissa;
	}

	[Inline] public static int32 DzDecompress(int32 dz) => 1 << dz;
	[Inline] public static int32 DzCompressGpu(int32 dz) => Max(FindMsb(dz), 0);
}
