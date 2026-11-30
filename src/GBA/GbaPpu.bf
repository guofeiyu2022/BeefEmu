// Ported from ares (ISC license), ares/gba/ppu/{ppu,background,object,window,dac,io,memory,color}.cpp
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
//
// Only ares' default renderer is ported (pixelAccuracy = false): each scanline is rendered in one batch at
// `renderingCycle`, while sprite evaluation (Objects.Step) still runs once per cycle. The cycle-accurate
// pixel pipeline of ares is not ported.
using System;

namespace BeefEmu.GBA;

struct Pixel
{
	public bool enable;
	public uint8 priority;   // n2
	public uint16 color;     // n15
	public bool directColor; // BG2 only
	public bool translucent; // OBJ only
	public bool mosaic;      // OBJ only
	public bool window;      // OBJ only (IN2)

	public static Pixel Make(bool enable, uint8 priority, uint16 color)
	{
		Pixel p = default;
		p.enable = enable; p.priority = priority; p.color = color;
		return p;
	}
}

static class Bits28
{
	// i28: sign-extend the low 28 bits
	[Inline] public static int32 S28(uint32 v) => (int32)(v << 4) >> 4;

	// replace `width` bits at `lo` of the raw 28-bit value and re-extend the sign
	public static void Set(ref int32 v, int lo, int width, uint32 data)
	{
		uint32 raw = (uint32)v & 0x0fffffff;
		uint32 m = (uint32)((1UL << width) - 1) << lo;
		raw = (raw & ~m) | ((data << lo) & m);
		v = S28(raw);
	}
}

class Background
{
	public uint32 id; // BG0..BG3 = 1..4

	// io
	public bool[4] enable;
	public uint32 priority;       // n2
	public uint32 characterBase;  // n2
	public uint32 unused;         // n2
	public bool mosaic;
	public uint32 colorMode;      // n1
	public uint32 screenBase;     // n5
	public bool affineWrap;       // BG2, BG3 only
	public uint32 screenSize;     // n2
	public uint32 hoffset;        // n9
	public uint32 voffset;        // n9
	// BG2, BG3 only
	public int32 pa, pb, pc, pd;  // i16
	public int32 x, y;            // i28
	// internal
	public int32 lx, ly;          // i28

	// latch
	uint32 latchCharacter;  // n10
	bool latchHflip, latchVflip;
	uint32 latchPalette;    // n4
	uint32 latchData;       // n16
	bool latchActive;
	uint32 latchPx;         // n3

	// affine
	uint32 affScreenSize, affScreenWrap, affHmosaic, affVmosaic, affCx, affCy, affTx, affTy, affCharacter;

	public Pixel[240] output;
	public Pixel mosaicLatch;
	uint32 mosaicOffset;
	uint32 vmosaic;
	int32 fx, fy; // i28

	Ppu mPpu;

	public this(Ppu ppu) { mPpu = ppu; }

	public void SetEnable(bool status)
	{
		enable[3] = status;
		for (int i < 4) enable[i] = enable[i] & status;
	}

	public void Scanline(uint32 y)
	{
		mosaicOffset = 0;
		for (int i < 240) output[i] = default;
		latchActive = false;
		if (!mosaic || (y % (1 + mPpu.mMosaicHeight)) == 0)
		{
			vmosaic = y;
			affHmosaic = (uint32)lx;
			affVmosaic = (uint32)ly;
			lx = Bits28.S28((uint32)(lx + pb));
			ly = Bits28.S28((uint32)(ly + pd));
		}
	}

	public void OutputPixel(uint32 x, uint32 y)
	{
		// horizontal mosaic
		if (mosaicOffset == 0)
		{
			mosaicOffset = 1 + mPpu.mMosaicWidth;
			mosaicLatch = output[x];
		}
		else if (!mosaic)
		{
			mosaicLatch = output[x];
		}
		mosaicOffset--;
	}

	public void Run(int32 x, uint32 y)
	{
		uint32 mode = mPpu.mBgMode;
		switch (id)
		{
		case Ppu.BG0:
			if (mode <= 1) { LinearFetchTileMap(x, y); LinearRender(x, y); }
		case Ppu.BG1:
			if (mode <= 1) { LinearFetchTileMap(x, y); LinearRender(x, y); }
		case Ppu.BG2:
			if (mode == 0) { LinearFetchTileMap(x, y); LinearRender(x, y); }
			else if (mode <= 2) { AffineFetchTileMap((uint32)x, y); AffineFetchTileData((uint32)x, y); }
			else if (mode <= 5) { Bitmap((uint32)x, y); }
		case Ppu.BG3:
			if (mode == 0) { LinearFetchTileMap(x, y); LinearRender(x, y); }
			else if (mode == 2) { AffineFetchTileMap((uint32)x, y); AffineFetchTileData((uint32)x, y); }
		}
	}

	void LinearFetchTileMap(int32 x, uint32 y)
	{
		if (mPpu.Blank() || !enable[0]) return;
		fx = Bits28.S28((uint32)(x + (int32)hoffset));
		fy = Bits28.S28((uint32)((int32)vmosaic + (int32)voffset));
		uint32 px = (uint32)fx & 7;
		if (px == 0)
		{
			// fetch tilemap
			uint32 tx = (uint32)(fx >> 3) & 63;
			uint32 ty = (uint32)(fy >> 3) & 63;
			uint32 offset = ((ty & 31) << 5) | (tx & 31);
			if ((screenSize & 1) != 0 && (tx & 32) != 0) offset += 32 << 5;
			if ((screenSize & 2) != 0 && (ty & 32) != 0) offset += (uint32)(32 << (int)(5 + (screenSize & 1)));
			offset = (screenBase << 11) + (offset << 1);
			uint32 tilemap = mPpu.ReadVRAM_BG(Arm7tdmi.Half, offset);
			latchCharacter = tilemap & 0x3ff;
			latchHflip = ((tilemap >> 10) & 1) != 0;
			latchVflip = ((tilemap >> 11) & 1) != 0;
			latchPalette = (tilemap >> 12) & 15;
			latchActive = true;
			latchPx = 0;
		}
	}

	void LinearFetchTileData()
	{
		uint32 px = latchPx & 7;
		uint32 py = (uint32)fy & 7;
		if (latchHflip) px = ~px & 7;
		if (latchVflip) py = ~py & 7;
		uint32 tileOffset = ((latchCharacter << 5) + (py << 2)) << (int)colorMode;
		uint32 pixelOffset = px >> (int)(1 - colorMode);
		uint32 offset = (characterBase << 14) + tileOffset + pixelOffset;
		latchData = mPpu.ReadVRAM_BG(Arm7tdmi.Half, offset);
	}

	void LinearRender(int32 x, uint32 y)
	{
		if (mPpu.Blank() || !enable[0]) return;
		if (!latchActive) return;
		uint32 px = latchPx & 7;
		if (((px << (int)colorMode) & 3) == 0) LinearFetchTileData();
		if (latchHflip) px = ~px & 7;
		uint32 color = latchData & 0xffff;
		if (colorMode == 0)
		{
			color >>= (int)((px & 3) * 4);
			color = color & 15;
		}
		else
		{
			color >>= (int)((px & 1) * 8);
			color = color & 255;
		}
		if (color != 0)
		{
			if (x >= 0 && x < 240)
			{
				if (colorMode == 0) color |= latchPalette << 4;
				output[x].enable = true;
				output[x].priority = (uint8)priority;
				output[x].color = (uint16)color;
			}
		}
		latchPx = (latchPx + 1) & 7;
		if (latchPx == 0) latchActive = false;
	}

	void AffineFetchTileMap(uint32 x, uint32 y)
	{
		if (mPpu.Blank() || !enable[0]) return;
		if (x == 0)
		{
			fx = (int32)affHmosaic;
			fy = (int32)affVmosaic;
		}
		affScreenSize = 16U << (int)screenSize;
		affScreenWrap = (1U << (int)(affineWrap ? 7 + screenSize : 20)) - 1;
		affCx = (uint32)(fx >> 8) & affScreenWrap;
		affCy = (uint32)(fy >> 8) & affScreenWrap;
		affTx = affCx >> 3;
		affTy = affCy >> 3;
		affCharacter = mPpu.ReadVRAM_BG(Arm7tdmi.Byte, (screenBase << 11) + affTy * affScreenSize + affTx) & 0xff;
	}

	void AffineFetchTileData(uint32 x, uint32 y)
	{
		if (mPpu.Blank() || !enable[0]) return;
		uint32 px = affCx & 7;
		uint32 py = affCy & 7;
		uint32 color = mPpu.ReadVRAM_BG(Arm7tdmi.Byte, (characterBase << 14) + (affCharacter << 6) + (py << 3) + px) & 0xff;
		if (affTx < affScreenSize && affTy < affScreenSize)
		{
			if (color != 0)
			{
				if (x < 240)
				{
					output[x].enable = true;
					output[x].priority = (uint8)priority;
					output[x].color = (uint16)color;
				}
			}
		}
		fx = Bits28.S28((uint32)(fx + pa));
		fy = Bits28.S28((uint32)(fy + pc));
	}

	void Bitmap(uint32 x, uint32 y)
	{
		if (mPpu.Blank() || !enable[0]) return;
		if (x == 0)
		{
			fx = (int32)affHmosaic;
			fy = (int32)affVmosaic;
		}
		uint32 mode = mPpu.mBgMode;
		uint32 depth = mode != 4 ? 1U : 0U; // 0 = 8-bit (mode 4); 1 = 15-bit (mode 3, mode 5)
		uint32 width = mode == 5 ? 160U : 240U;
		uint32 height = mode == 5 ? 128U : 160U;
		uint32 accessMode = depth != 0 ? Arm7tdmi.Half : Arm7tdmi.Byte;
		uint32 baseAddress = mode == 3 ? 0U : 0xa000U * mPpu.mBgFrame;
		uint32 px = (uint32)(fx >> 8);
		uint32 py = (uint32)(fy >> 8);
		uint32 offset = py * width + px;
		uint32 color = mPpu.ReadVRAM_BG(accessMode, baseAddress + (offset << (int)depth)) & 0x7fff;
		if (px < width && py < height)
		{
			if (depth != 0 || color != 0) // 8bpp color 0 is transparent; 15bpp color is always opaque
			{
				if (x < 240)
				{
					if (depth != 0) output[x].directColor = true;
					output[x].enable = true;
					output[x].priority = (uint8)priority;
					output[x].color = (uint16)color;
				}
			}
		}
		fx = Bits28.S28((uint32)(fx + pa));
		fy = Bits28.S28((uint32)(fy + pc));
	}

	public void Power(uint32 id)
	{
		this.id = id;
		for (int i < 4) enable[i] = false;
		priority = 0; characterBase = 0; unused = 0; mosaic = false; colorMode = 0; screenBase = 0;
		affineWrap = false; screenSize = 0; hoffset = 0; voffset = 0;
		pa = 0; pb = 0; pc = 0; pd = 0; x = 0; y = 0; lx = 0; ly = 0;
		latchCharacter = 0; latchHflip = false; latchVflip = false; latchPalette = 0; latchData = 0; latchActive = false; latchPx = 0;
		affScreenSize = 0; affScreenWrap = 0; affHmosaic = 0; affVmosaic = 0; affCx = 0; affCy = 0; affTx = 0; affTy = 0; affCharacter = 0;
		for (int i < 240) output[i] = default;
		mosaicLatch = default;
		mosaicOffset = 0;
		vmosaic = 0;
		fx = 0; fy = 0;
	}
}

struct ObjLatch
{
	public bool affine;
	public bool affineSize;
	public uint32 mode;        // n2
	public bool mosaic;
	public uint32 colors;      // n1
	public uint32 x;           // n9
	public uint32 affineParam; // n5
	public bool hflip, vflip;
	public uint32 character;   // n10
	public uint32 priority;    // n2
	public uint32 palette;     // n4
	public uint32 width, height;
	public uint32 px;          // n9
	public uint32 py;          // n8
	public int32 pa, pb, pc, pd; // i16
}

class Objects
{
	enum State { ReadA01, ReadA2, ReadPA, ReadPB, ReadPC, ReadPD }

	// io
	public bool[4] enable;
	public bool hblank;       // 1 = allow access to OAM during Hblank
	public bool mapping;      // 0 = two-dimensional, 1 = one-dimensional
	public uint32 mosaicWidth;  // n4
	public uint32 mosaicHeight; // n4

	ObjLatch[2] latch;
	Pixel[240] lineBuffer0;
	Pixel[240] lineBuffer1;
	public Pixel output;
	public Pixel mosaicLatch;
	uint32 renderY;
	int32 mosaicY;
	uint32 hmosaicOffset;   // n4
	uint32 vmosaicOffset;   // n4
	uint32 objIndex;        // n7
	bool active;
	public bool Active => active;
	bool activeCycle;
	bool vramStageReady;
	bool vramStageActive;
	State state;

	Ppu mPpu;

	public this(Ppu ppu) { mPpu = ppu; }

	Pixel* LineBuffer(uint32 y) => (y & 1) == 0 ? &lineBuffer0[0] : &lineBuffer1[0];

	public void SetEnable(bool status)
	{
		enable[3] = status;
		for (int i < 4) enable[i] = enable[i] & status;
	}

	void GoToNext()
	{
		objIndex = (objIndex + 1) & 0x7f;
		if (objIndex == 0) active = false;
	}

	static readonly uint32[16] sWidths = .(8, 16, 32, 64, 16, 32, 32, 64, 8, 8, 16, 32, 8, 8, 8, 8);
	static readonly uint32[16] sHeights = .(8, 16, 32, 64, 8, 8, 16, 32, 16, 32, 32, 64, 8, 8, 8, 8);

	void ReadA01(uint32 y)
	{
		uint32 attr0 = mPpu.mOam[(objIndex << 2 | 0) & 511];
		uint32 ypos = attr0 & 0xff;
		latch[1].affine = ((attr0 >> 8) & 1) != 0;
		latch[1].affineSize = ((attr0 >> 9) & 1) != 0;
		latch[1].mode = (attr0 >> 10) & 3;
		latch[1].mosaic = ((attr0 >> 12) & 1) != 0;
		latch[1].colors = (attr0 >> 13) & 1;  // 0 = 16, 1 = 256
		uint32 shape = (attr0 >> 14) & 3;     // 0 = square, 1 = horizontal, 2 = vertical

		uint32 attr1 = mPpu.mOam[(objIndex << 2 | 1) & 511];
		latch[1].x = attr1 & 0x1ff;
		latch[1].affineParam = (attr1 >> 9) & 31;
		latch[1].hflip = ((attr1 >> 12) & 1) != 0;
		latch[1].vflip = ((attr1 >> 13) & 1) != 0;
		uint32 size = (attr1 >> 14) & 3;

		latch[1].width = sWidths[shape * 4 + size];
		latch[1].height = sHeights[shape * 4 + size];

		// clip left edge if offscreen
		latch[1].px = 0;
		if (latch[1].x >= 240) latch[1].px = (latch[1].px - latch[1].x) & 0x1ff;
		if (!latch[1].affine) latch[1].px &= ~1U;
		latch[1].py = (y - ypos) & 0xff;

		int sizeShift = latch[1].affineSize ? 1 : 0;
		if ((!latch[1].affine && latch[1].affineSize) || (latch[1].py >= (latch[1].height << sizeShift)) || (latch[1].px >= (latch[1].width << sizeShift)))
		{
			// object is hidden - skip rendering
			GoToNext();
			state = .ReadA01;
		}
		else
		{
			if (latch[1].mosaic)
				latch[1].py = (ypos >= 160 || mosaicY - (int32)ypos >= 0 ? (uint32)(mosaicY - (int32)ypos) : 0U) & 0xff;
			state = .ReadA2;
		}
	}

	void ReadA2()
	{
		latch[0] = latch[1];
		uint32 attr2 = mPpu.mOam[(objIndex << 2 | 2) & 511];
		latch[0].character = attr2 & 0x3ff;
		latch[0].priority = (attr2 >> 10) & 3;
		latch[0].palette = (attr2 >> 12) & 15;
		if (!latch[0].affine)
		{
			GoToNext();
			state = .ReadA01;
			vramStageReady = true;
		}
		else
		{
			state = .ReadPA;
		}
	}

	void DrawObject(uint32 y)
	{
		Pixel* buffer = LineBuffer(y);

		// center-of-sprite coordinates
		int32 centerX = (int32)(latch[0].width >> 1);
		int32 centerY = (int32)(latch[0].height >> 1);
		int sizeShift = latch[0].affineSize ? 1 : 0;

		// current coordinates
		int32 currentX = -(centerX << sizeShift) + (int32)latch[0].px;
		int32 currentY = -(centerY << sizeShift) + (int32)latch[0].py;

		// fractional pixel coordinates
		int32 fx = Bits28.S28((uint32)(currentX * latch[0].pa + currentY * latch[0].pb));
		int32 fy = Bits28.S28((uint32)(currentX * latch[0].pc + currentY * latch[0].pd));

		// calculate address within tile
		uint32 sx, sy;
		if (!latch[0].affine)
		{
			sx = latch[0].px ^ (latch[0].hflip ? latch[0].width - 1 : 0);
			sy = latch[0].py ^ (latch[0].vflip ? latch[0].height - 1 : 0);
		}
		else
		{
			sx = (uint32)((fx >> 8) + centerX);
			sy = (uint32)((fy >> 8) + centerY);
		}
		uint32 subTileAddr = (((sy & 7) * 8 + (sx & 7)) >> (int)(latch[0].colors == 0 ? 1 : 0)) & 63;

		// calculate address of tile
		uint32 tileAddr;
		if (mapping)
		{
			uint32 offset = (sy >> 3) * (latch[0].width >> 3) + (sx >> 3);
			tileAddr = (latch[0].character + (offset << (int)latch[0].colors)) & 0x3ff;
		}
		else
		{
			uint32 row = ((latch[0].character >> 5) + (sy >> 3)) & 31;
			uint32 rowEntry = (latch[0].character + ((sx >> 3) << (int)latch[0].colors)) & 31;
			tileAddr = ((row << 5) + rowEntry) & 0x3ff;
		}

		// output pixel
		uint32 color = mPpu.ReadObjectVRAM((tileAddr << 5) + subTileAddr);
		if (latch[0].colors == 0) color = (sx & 1) != 0 ? color >> 4 : color & 15;

		uint32 bx = (latch[0].x + latch[0].px) & 0x1ff;
		if (bx < 240 && sx < latch[0].width && sy < latch[0].height)
		{
			if ((latch[0].mode & 2) != 0)
			{
				if (color != 0)
					buffer[bx].window = true;
			}
			else if (!buffer[bx].enable || latch[0].priority < buffer[bx].priority)
			{
				buffer[bx].priority = (uint8)latch[0].priority; // updated regardless of transparency
				buffer[bx].mosaic = latch[0].mosaic;            // updated regardless of transparency
				if (color != 0)
				{
					if (latch[0].colors == 0) color = latch[0].palette * 16 + color;
					buffer[bx].enable = true;
					buffer[bx].color = (uint16)(256 + color);
					buffer[bx].translucent = latch[0].mode == 1;
				}
			}
		}

		latch[0].px = (latch[0].px + 1) & 0x1ff;
		if (latch[0].px == (latch[0].width << sizeShift)) vramStageActive = false;
	}

	void StepOAM()
	{
		if (!active) return;
		switch (state)
		{
		case .ReadA01:
			ReadA01(renderY);
		case .ReadA2:
			ReadA2();
		case .ReadPA:
			latch[0].pa = (int32)(int16)mPpu.mOam[((latch[0].affineParam << 4) | 0x3) & 511];
			state = .ReadPB;
		case .ReadPB:
			latch[0].pb = (int32)(int16)mPpu.mOam[((latch[0].affineParam << 4) | 0x7) & 511];
			state = .ReadPC;
		case .ReadPC:
			latch[0].pc = (int32)(int16)mPpu.mOam[((latch[0].affineParam << 4) | 0xb) & 511];
			state = .ReadPD;
		case .ReadPD:
			latch[0].pd = (int32)(int16)mPpu.mOam[((latch[0].affineParam << 4) | 0xf) & 511];
			GoToNext();
			vramStageReady = true;
			state = .ReadA01;
		}
		mPpu.mOamAccessed = true;
	}

	public void Step()
	{
		if (activeCycle)
		{
			if (vramStageReady)
			{
				vramStageReady = false;
				vramStageActive = true;
				// affine sprites do not access VRAM on first cycle
				if (!latch[0].affine)
				{
					DrawObject(renderY);
					DrawObject(renderY);
				}
				StepOAM();
			}
			else if (vramStageActive)
			{
				DrawObject(renderY);
				if (!latch[0].affine) DrawObject(renderY);
				if (!vramStageActive) StepOAM();
			}
			else
			{
				StepOAM();
			}
		}
		activeCycle = !activeCycle;
	}

	public void Scanline(uint32 y)
	{
		if (y >= 160) return;
		hmosaicOffset = mosaicWidth;
		if (y == 0 || vmosaicOffset == mosaicHeight)
		{
			vmosaicOffset = 0;
			mosaicY = (int32)y;
		}
		else
		{
			vmosaicOffset = (vmosaicOffset + 1) & 15;
		}

		Pixel* buffer = LineBuffer(y);
		for (int i < 240) buffer[i] = default;

		if (mPpu.mForceBlank[1] || mPpu.mGba.mCpu.Stopped || !enable[1]) return; // checks if display conditions will be met next scanline
		renderY = y;
		objIndex = 0;
		active = true;
		activeCycle = true;
		vramStageReady = false;
		vramStageActive = false;
		state = .ReadA01;
	}

	public void ScanlineEnd()
	{
		if (hblank)
		{
			active = false;
			vramStageReady = false;
			vramStageActive = false;
		}
	}

	public void RenderScanline(uint32 y)
	{
		Scanline(y);
		int n = hblank ? 964 : 1232;
		for (int i < n) Step();
		active = false;
		vramStageReady = false;
		vramStageActive = false;
		mPpu.ObjReleaseBus();
	}

	public void OutputPixel(uint32 x, uint32 y)
	{
		output = default;
		if (mPpu.Blank() || !enable[0])
		{
			mosaicLatch = default;
			return;
		}

		Pixel* buffer = LineBuffer(y);
		output = buffer[x];

		if (hmosaicOffset == mosaicWidth)
		{
			hmosaicOffset = 0;
			mosaicLatch = output;
		}
		else
		{
			hmosaicOffset = (hmosaicOffset + 1) & 15;
		}

		if (!mosaicLatch.mosaic || !output.mosaic || (output.priority < mosaicLatch.priority))
			mosaicLatch = output;
	}

	public void Power()
	{
		for (int i < 4) enable[i] = false;
		hblank = false; mapping = false; mosaicWidth = 0; mosaicHeight = 0;
		latch[0] = default; latch[1] = default;
		for (int i < 240) { lineBuffer0[i] = default; lineBuffer1[i] = default; }
		output = default;
		mosaicLatch = default;
		renderY = 0;
		mosaicY = 0;
		hmosaicOffset = 0;
		vmosaicOffset = 0;
		objIndex = 0;
		active = false;
		activeCycle = false;
		state = .ReadA01;
	}
}

class PpuWindow
{
	public uint32 id; // IN0, IN1, IN2, OUT
	public bool enable;
	public bool[6] active;
	// IN0, IN1 only
	public uint32 x1, x2, y1, y2; // n8
	public bool[256] output;      // IN0, IN1, IN2 only
	bool h;
	bool v;

	public void Scanline(uint32 y)
	{
		if (y == y1) v = true;
		if (y == y2) v = false;
	}

	public void Run(uint32 x, uint32 y)
	{
		if (x == x1) h = true;
		if (x == x2) h = false;
		output[x] = h && v;
	}

	public void Power(uint32 id)
	{
		this.id = id;
		enable = false;
		for (int i < 6) active[i] = false;
		x1 = 0; x2 = 0; y1 = 0; y2 = 0;
		for (int i < 256) output[i] = false;
		h = false;
		v = false;
	}
}

class Dac
{
	// io
	public uint32 blendMode;       // n2
	public bool[6] blendAbove;
	public bool[6] blendBelow;
	public uint32 blendEVA;        // n5
	public uint32 blendEVB;
	public uint32 blendEVY;

	uint32 aboveLayer;
	uint32 belowLayer;
	uint32 color;     // n15
	bool blending;
	Pixel[6] layers;
	uint32 lineOffset;

	Ppu mPpu;

	public this(Ppu ppu) { mPpu = ppu; }

	public void Scanline(uint32 y)
	{
		lineOffset = y * 240;
	}

	public void UpperLayer(uint32 x, uint32 y)
	{
		let ppu = mPpu;
		if (ppu.Blank())
		{
			color = 0x7fff;
			blending = false;
			return;
		}

		// determine active window
		bool[6] active = .(true, true, true, true, true, true); // enable all layers if no windows are enabled
		if (ppu.mWindow0.enable || ppu.mWindow1.enable || ppu.mWindow2.enable)
		{
			for (int i < 6) active[i] = ppu.mWindow3.active[i];
			if (ppu.mWindow2.enable && ppu.mWindow2.output[x]) for (int i < 6) active[i] = ppu.mWindow2.active[i];
			if (ppu.mWindow1.enable && ppu.mWindow1.output[x]) for (int i < 6) active[i] = ppu.mWindow1.active[i];
			if (ppu.mWindow0.enable && ppu.mWindow0.output[x]) for (int i < 6) active[i] = ppu.mWindow0.active[i];
		}

		// priority sorting: find topmost two pixels
		layers[Ppu.OBJ] = ppu.mObjects.mosaicLatch;
		layers[Ppu.BG0] = ppu.mBg0.mosaicLatch;
		layers[Ppu.BG1] = ppu.mBg1.mosaicLatch;
		layers[Ppu.BG2] = ppu.mBg2.mosaicLatch;
		layers[Ppu.BG3] = ppu.mBg3.mosaicLatch;
		layers[Ppu.SFX] = Pixel.Make(true, 3, 0);

		// topmost two by (priority, layer index); identical to the reference nested loops, which keep overwriting
		// above/below so the last match (lowest priority value, lowest index) ends on top
		aboveLayer = 5;
		belowLayer = 5;
		int32 best = 0x7fff, second = 0x7fff;
		for (int32 layer < 6)
		{
			ref Pixel lp = ref layers[layer];
			if (lp.enable && active[layer])
			{
				int32 key = (int32)lp.priority * 8 + layer;
				if (key < best) { second = best; best = key; }
				else if (key < second) second = key;
			}
		}
		if (best != 0x7fff)
		{
			aboveLayer = (uint32)(best & 7);
			if (second != 0x7fff) belowLayer = (uint32)(second & 7);
		}

		let above = layers[aboveLayer];
		color = PramLookup(above);

		// color blending
		if (above.translucent && blendBelow[belowLayer])
		{
			blending = true;
			return;
		}

		if (active[Ppu.SFX])
		{
			uint32 evy = Min32(16, blendEVY);
			if (blendMode == 1 && blendAbove[aboveLayer] && blendBelow[belowLayer])
			{
				blending = true;
				return;
			}
			else if (blendMode == 2 && blendAbove[aboveLayer])
			{
				color = Blend(color, 16 - evy, 0x7fff, evy);
			}
			else if (blendMode == 3 && blendAbove[aboveLayer])
			{
				color = Blend(color, 16 - evy, 0x0000, evy);
			}
		}

		blending = false;
	}

	public void LowerLayer(uint32 x, uint32 y)
	{
		if (blending)
		{
			let below = layers[belowLayer];
			uint32 eva = Min32(16, blendEVA);
			uint32 evb = Min32(16, blendEVB);
			color = Blend(color, eva, PramLookup(below), evb);
		}
		mPpu.mFrame15[lineOffset + x] = (uint16)color;
	}

	uint32 PramLookup(Pixel layer)
	{
		if (layer.directColor) return layer.color;
		mPpu.mPramAccessed = true;
		return mPpu.mPram[layer.color & 511];
	}

	static uint32 Min32(uint32 a, uint32 b) => a < b ? a : b;

	static uint32 Blend(uint32 above, uint32 eva, uint32 below, uint32 evb)
	{
		uint32 ar = (above >> 0) & 31, ag = (above >> 5) & 31, ab = (above >> 10) & 31;
		uint32 br = (below >> 0) & 31, bg = (below >> 5) & 31, bb = (below >> 10) & 31;
		uint32 r = (ar * eva + br * evb) >> 4;
		uint32 g = (ag * eva + bg * evb) >> 4;
		uint32 b = (ab * eva + bb * evb) >> 4;
		return (Min32(31, r) << 0) | (Min32(31, g) << 5) | (Min32(31, b) << 10);
	}

	public void Power()
	{
		blendMode = 0;
		for (int i < 6) { blendAbove[i] = false; blendBelow[i] = false; }
		blendEVA = 0; blendEVB = 0; blendEVY = 0;
	}
}

class Ppu : IThreadMain, IIo
{
	// layer ordering is {OBJ, BG0-BG3, SFX}; I/O register order is {BG0-BG3, OBJ, SFX}
	public const uint32 OBJ = 0, BG0 = 1, BG1 = 2, BG2 = 3, BG3 = 4, SFX = 5;
	public const uint32 IN0 = 0, IN1 = 1, IN2 = 2, OUT = 3;

	public Gba mGba;
	public Thread mThread;

	public uint8[] mVram = new uint8[96 * 1024] ~ delete _;  // 96KB
	public uint16[] mPram = new uint16[512] ~ delete _;
	public uint16[] mOam = new uint16[512] ~ delete _;

	// shared background io
	public uint32 mBgMode;        // n3
	public uint32 mBgFrame;       // n1
	public uint32 mMosaicWidth;   // n5
	public uint32 mMosaicHeight;  // n5

	public bool mGameBoyColorMode;
	public bool[4] mForceBlank;
	public bool mGreenSwap;

	public Background mBg0, mBg1, mBg2, mBg3;
	public Objects mObjects;
	public PpuWindow mWindow0 = new .() ~ delete _;
	public PpuWindow mWindow1 = new .() ~ delete _;
	public PpuWindow mWindow2 = new .() ~ delete _;
	public PpuWindow mWindow3 = new .() ~ delete _;
	public Dac mDac;

	public bool mPramAccessed;
	public bool mVramAccessedBG;
	public bool mVramAccessedOBJ;
	public bool mOamAccessed;
	uint32 mRenderingCycle;

	// output: 15-bit colors written by the DAC, converted to ARGB at the end of each frame
	public uint16[] mFrame15 = new uint16[240 * 160] ~ delete _;
	public uint32[] mFrame = new uint32[240 * 160] ~ delete _;
	uint32[] mPalette = new uint32[32768] ~ delete _;

	public this(Gba gba)
	{
		mGba = gba;
		mThread = new Thread(gba.mSched, this);
		mBg0 = new Background(this); mBg1 = new Background(this); mBg2 = new Background(this); mBg3 = new Background(this);
		mObjects = new Objects(this);
		mDac = new Dac(this);
		BuildPalette();
	}

	public ~this()
	{
		delete mThread;
		delete mBg0; delete mBg1; delete mBg2; delete mBg3;
		delete mObjects;
		delete mDac;
	}

	// ---- color.cpp (color emulation is on by default in ares) ----
	void BuildPalette()
	{
		for (uint32 c < 32768)
		{
			double R = c & 31, G = (c >> 5) & 31, B = (c >> 10) & 31;
			const double lcdGamma = 4.0;
			const double outGamma = 2.2;
			double lb = Math.Pow(B / 31.0, lcdGamma);
			double lg = Math.Pow(G / 31.0, lcdGamma);
			double lr = Math.Pow(R / 31.0, lcdGamma);
			double r = Math.Pow((0 * lb + 50 * lg + 240 * lr) / 255, 1 / outGamma) * (double)(0xffff * 255 / 280);
			double g = Math.Pow((30 * lb + 230 * lg + 10 * lr) / 255, 1 / outGamma) * (double)(0xffff * 255 / 280);
			double b = Math.Pow((220 * lb + 10 * lg + 50 * lr) / 255, 1 / outGamma) * (double)(0xffff * 255 / 280);
			uint32 r8 = ((uint32)r) >> 8, g8 = ((uint32)g) >> 8, b8 = ((uint32)b) >> 8;
			mPalette[c] = 0xff000000 | (r8 << 16) | (g8 << 8) | b8;
		}
	}

	public void Power(Bus bus)
	{
		mThread.Create(Gba.Frequency);
		for (uint32 n = 0x000; n <= 0x055; n++) bus.mIo[n] = this;
		for (int n < mVram.Count) mVram[n] = 0;
		for (int n < 512) { mPram[n] = 0; mOam[n] = 0; }

		mBgMode = 0; mBgFrame = 0; mMosaicWidth = 0; mMosaicHeight = 0;
		mGameBoyColorMode = false;
		for (int i < 4) mForceBlank[i] = false;
		mGreenSwap = false;
		mPramAccessed = false; mVramAccessedBG = false; mVramAccessedOBJ = false; mOamAccessed = false;

		mBg0.Power(BG0);
		mBg1.Power(BG1);
		mBg2.Power(BG2);
		mBg3.Power(BG3);
		mObjects.Power();
		mWindow0.Power(IN0);
		mWindow1.Power(IN1);
		mWindow2.Power(IN2);
		mWindow3.Power(OUT);
		mDac.Power();

		mRenderingCycle = 42; // by default, render at first cycle of pixel output

		// some games need a later render point; ares keys this off the game code
		uint32 g0 = mGba.mCart.ReadRom(0xac, true), g1 = mGba.mCart.ReadRom(0xae, true);
		if ((uint8)g0 == (uint8)'A' && (uint8)(g0 >> 8) == (uint8)'W' && (uint8)g1 == (uint8)'R'
			&& ((uint8)(g1 >> 8) == (uint8)'E' || (uint8)(g1 >> 8) == (uint8)'P'))
			mRenderingCycle = 512; // Advance Wars (USA / Europe)
	}

	public bool Blank() => mForceBlank[0] || mGba.mCpu.Stopped;

	void Step(uint32 clocks)
	{
		let cpuThread = mGba.mCpu.mThread;
		let displayThread = mGba.mDisplay.mThread;
		uint32 c = 0;
		while (c < clocks)
		{
			uint32 steps = 1;
			if (!mObjects.Active)
			{
				// Without per-cycle object work, step up to (and including) the cycle after which one of the
				// synchronize checks below would switch threads; nothing observable happens in between.
				uint64 s = mThread.mScalar;
				uint64 m = clocks - c;
				if (cpuThread.mClock >= mThread.mClock) { let k = (cpuThread.mClock - mThread.mClock) / s + 1; if (k < m) m = k; }
				if (displayThread.mClock >= mThread.mClock) { let k = (displayThread.mClock - mThread.mClock) / s + 1; if (k < m) m = k; }
				steps = (uint32)m;
			}
			else mObjects.Step();
			c += steps;
			mThread.mClock += mThread.mScalar * steps; // Thread::step(steps)
			// Thread::synchronize(cpu, display): only call out when a switch can actually happen
			if (cpuThread.mClock < mThread.mClock) mThread.Synchronize(cpuThread);
			if (displayThread.mClock < mThread.mClock) mThread.Synchronize(displayThread);
			mVramAccessedOBJ = false; // ObjReleaseBus()
			mOamAccessed = false;
		}
	}

	public void Main()
	{
		if (mGba.mDisplay.mVcounter == 0)
		{
			Frame();
			mBg2.lx = mBg2.x;
			mBg2.ly = mBg2.y;
			mBg3.lx = mBg3.x;
			mBg3.ly = mBg3.y;
		}

		uint32 y = mGba.mDisplay.mVcounter;

		// memory::move: shift the delayed-enable pipelines down by one
		mForceBlank[0] = mForceBlank[1]; mForceBlank[1] = mForceBlank[2]; mForceBlank[2] = mForceBlank[3];
		ShiftEnable(ref mBg0.enable); ShiftEnable(ref mBg1.enable); ShiftEnable(ref mBg2.enable); ShiftEnable(ref mBg3.enable);
		ShiftEnable(ref mObjects.enable);

		mBg0.Scanline(y);
		mBg1.Scanline(y);
		mBg2.Scanline(y);
		mBg3.Scanline(y);
		mWindow0.Scanline(y);
		mWindow1.Scanline(y);
		mDac.Scanline(y);

		Step(4);

		if (y < 160)
		{
			Step(mRenderingCycle);
			mObjects.RenderScanline((y + 1) % 228);
			for (int32 x < 247)
			{
				mBg0.Run(x - 7, y);
				mBg1.Run(x - 7, y);
				mBg2.Run(x - 7, y);
				mBg3.Run(x - 7, y);
			}
			for (uint32 x < 256) CycleWindow(x, y);
			for (uint32 x < 240)
			{
				CycleUpperLayer(x, y);
				mDac.LowerLayer(x, y);
			}
			BgReleaseBus();
			Step(1035 - mRenderingCycle);
		}
		else
		{
			Step(mRenderingCycle);
			mObjects.RenderScanline((y + 1) % 228);
			Step(1035 - mRenderingCycle);
		}

		Step(193);
	}

	static void ShiftEnable(ref bool[4] flags)
	{
		flags[0] = flags[1]; flags[1] = flags[2]; flags[2] = flags[3];
	}

	void CycleWindow(uint32 x, uint32 y)
	{
		mWindow0.Run(x, y);
		mWindow1.Run(x, y);
	}

	void CycleUpperLayer(uint32 x, uint32 y)
	{
		mBg0.OutputPixel(x, y);
		mBg1.OutputPixel(x, y);
		mBg2.OutputPixel(x, y);
		mBg3.OutputPixel(x, y);
		mObjects.OutputPixel(x, y);
		mWindow2.output[x] = mObjects.output.window;
		mDac.UpperLayer(x, y);
	}

	// PPU::frame(): convert the finished picture and leave the scheduler
	void Frame()
	{
		for (int i < 240 * 160) mFrame[i] = mPalette[mFrame15[i] & 0x7fff];
		mGba.mFrames++;
		mGba.mKeys.Poll();
		mGba.mSched.Exit();
	}

	// ---- memory.cpp ------------------------------------------------------------------------

	public void BgReleaseBus()
	{
		mPramAccessed = false;
		mVramAccessedBG = false;
	}

	public void ObjReleaseBus()
	{
		mVramAccessedOBJ = false;
		mOamAccessed = false;
	}

	public bool PramContention()
	{
		// approximate timings in scanline renderer, assuming no layer blending
		uint32 mode = mBgMode;
		if (mGba.mDisplay.mVcounter < 160 && !Blank() && mode != 3 && mode != 5)
		{
			uint32 hcounter = mGba.mCpu.mHcounter;
			if (hcounter < 46 || hcounter > 1005) return false;
			return (hcounter & 3) == 2;
		}
		return false;
	}

	public bool VramContention(uint32 address)
	{
		var address;
		address &= 0x1ffff;
		if (mBgMode < 3 && address >= 0x10000) return mVramAccessedOBJ;
		else if (address >= 0x14000) return mVramAccessedOBJ;
		return mVramAccessedBG;
	}

	public bool OamContention() => mOamAccessed;

	public uint32 ReadVRAM_BG(uint32 mode, uint32 address)
	{
		if (mBgMode < 3 && address >= 0x10000) return 0;
		else if (address >= 0x14000) return 0;
		mVramAccessedBG = true;
		uint32 half = ReadVRAM(mode, address);
		if ((mode & Arm7tdmi.Byte) != 0)
		{
			if ((address & 1) != 0) half >>= 8;
			half = half & 0xff;
		}
		return half;
	}

	public uint16 ReadVRAM(uint32 mode, uint32 address)
	{
		var address;
		address &= 0x1ffff;
		if (mBgMode >= 3 && address < 0x1c000 && address >= 0x18000) return 0;
		address &= (address & 0x10000) != 0 ? 0x17ffeU : 0x0fffeU;
		return (uint16)(mVram[address + 0] | ((uint32)mVram[address + 1] << 8));
	}

	public void WriteVRAM(uint32 mode, uint32 address, uint16 half)
	{
		var address;
		address &= 0x1ffff;
		if (mBgMode >= 3 && address < 0x1c000 && address >= 0x18000) return;
		address &= (address & 0x10000) != 0 ? 0x17fffU : 0x0ffffU;
		if ((mode & Arm7tdmi.Half) != 0)
		{
			address &= ~1U;
			mVram[address + 0] = (uint8)(half >> 0);
			mVram[address + 1] = (uint8)(half >> 8);
		}
		else if ((mode & Arm7tdmi.Byte) != 0)
		{
			// 8-bit writes to OBJ section of VRAM are ignored
			if (mBgMode <= 2 && address >= 0x10000) return;
			if (mBgMode <= 5 && address >= 0x14000) return;
			address &= ~1U;
			mVram[address + 0] = (uint8)half;
			mVram[address + 1] = (uint8)half;
		}
	}

	public uint16 ReadPRAM(uint32 mode, uint32 address) => mPram[(address >> 1) & 511];

	public void WritePRAM(uint32 mode, uint32 address, uint16 half)
	{
		if ((mode & Arm7tdmi.Byte) != 0)
		{
			uint16 b = (uint16)(half & 0xff);
			WritePRAM(Arm7tdmi.Half, address, (uint16)((b << 8) | b));
			return;
		}
		mPram[(address >> 1) & 511] = half;
	}

	public uint32 ReadOAM(uint32 mode, uint32 address)
	{
		var address;
		address &= 0x3ff;
		return mOam[(address >> 1) & ~1U & 511] | ((uint32)mOam[((address >> 1) | 1) & 511] << 16);
	}

	public void WriteOAM(uint32 mode, uint32 address, uint32 word)
	{
		if ((mode & Arm7tdmi.Word) != 0)
		{
			WriteOAM(Arm7tdmi.Half, address & ~2U, word >> 0);
			WriteOAM(Arm7tdmi.Half, address | 2, word >> 16);
			return;
		}
		if ((mode & Arm7tdmi.Byte) != 0) return; // 8-bit writes to OAM are ignored
		mOam[(address >> 1) & 511] = (uint16)word;
	}

	public uint32 ReadObjectVRAM(uint32 address)
	{
		if (mBgMode == 3 || mBgMode == 4 || mBgMode == 5)
		{
			if (address <= 0x3fff) return 0;
		}
		mVramAccessedOBJ = true;
		return mVram[0x10000 + (address & 0x7fff)];
	}

	// ---- io.cpp ----------------------------------------------------------------------------

	static uint32 B(bool v, int shift) => v ? (1U << shift) : 0U;

	uint32 BgCntLo(Background bg) => (bg.priority << 0) | (bg.characterBase << 2) | (bg.unused << 4) | B(bg.mosaic, 6) | (bg.colorMode << 7);
	uint32 BgCntHi(Background bg) => (bg.screenBase << 0) | B(bg.affineWrap, 5) | (bg.screenSize << 6);
	static uint32 WinActive(PpuWindow w)
		=> B(w.active[BG0], 0) | B(w.active[BG1], 1) | B(w.active[BG2], 2) | B(w.active[BG3], 3) | B(w.active[OBJ], 4) | B(w.active[SFX], 5);

	public uint8 ReadIO(uint32 address)
	{
		mGba.mCpu.mThread.Synchronize(mThread);
		switch (address)
		{
		// DISPCNT
		case 0x0400'0000:
			return (uint8)((mBgMode << 0) | B(mGameBoyColorMode, 3) | (mBgFrame << 4) | B(mObjects.hblank, 5)
				| B(mObjects.mapping, 6) | B(mForceBlank[3], 7));
		case 0x0400'0001:
			return (uint8)(B(mBg0.enable[3], 0) | B(mBg1.enable[3], 1) | B(mBg2.enable[3], 2) | B(mBg3.enable[3], 3)
				| B(mObjects.enable[3], 4) | B(mWindow0.enable, 5) | B(mWindow1.enable, 6) | B(mWindow2.enable, 7));

		// GRSWP
		case 0x0400'0002: return mGreenSwap ? 1 : 0;
		case 0x0400'0003: return 0;

		// BGnCNT
		case 0x0400'0008: return (uint8)BgCntLo(mBg0);
		case 0x0400'0009: return (uint8)BgCntHi(mBg0);
		case 0x0400'000a: return (uint8)BgCntLo(mBg1);
		case 0x0400'000b: return (uint8)BgCntHi(mBg1);
		case 0x0400'000c: return (uint8)BgCntLo(mBg2);
		case 0x0400'000d: return (uint8)BgCntHi(mBg2);
		case 0x0400'000e: return (uint8)BgCntLo(mBg3);
		case 0x0400'000f: return (uint8)BgCntHi(mBg3);

		// WININ0, WININ1, WINOUT, WININ2 (ares maps WININ2 to 0x4b)
		case 0x0400'0048: return (uint8)WinActive(mWindow0);
		case 0x0400'0049: return (uint8)WinActive(mWindow1);
		case 0x0400'004a: return (uint8)WinActive(mWindow3);
		case 0x0400'004b: return (uint8)WinActive(mWindow2);

		// MOSAIC (write-only)
		// BLDCNT
		case 0x0400'0050:
			return (uint8)(B(mDac.blendAbove[BG0], 0) | B(mDac.blendAbove[BG1], 1) | B(mDac.blendAbove[BG2], 2)
				| B(mDac.blendAbove[BG3], 3) | B(mDac.blendAbove[OBJ], 4) | B(mDac.blendAbove[SFX], 5) | (mDac.blendMode << 6));
		case 0x0400'0051:
			return (uint8)(B(mDac.blendBelow[BG0], 0) | B(mDac.blendBelow[BG1], 1) | B(mDac.blendBelow[BG2], 2)
				| B(mDac.blendBelow[BG3], 3) | B(mDac.blendBelow[OBJ], 4) | B(mDac.blendBelow[SFX], 5));

		// BLDALPHA
		case 0x0400'0052: return (uint8)mDac.blendEVA;
		case 0x0400'0053: return (uint8)mDac.blendEVB;
		// BLDY (write-only)
		}
		return (uint8)(mGba.mCpu.mMdr >> (int)(8 * (address & 3)));
	}

	void WriteBgCntLo(Background bg, uint8 data)
	{
		bg.priority = (uint32)(data & 3);
		bg.characterBase = (uint32)((data >> 2) & 3);
		bg.unused = (uint32)((data >> 4) & 3);
		bg.mosaic = ((data >> 6) & 1) != 0;
		bg.colorMode = (uint32)((data >> 7) & 1);
	}

	void WriteBgCntHi(Background bg, uint8 data, bool hasAffineWrap)
	{
		bg.screenBase = (uint32)(data & 31);
		bg.affineWrap = hasAffineWrap ? ((data >> 5) & 1) != 0 : false;
		bg.screenSize = (uint32)((data >> 6) & 3);
	}

	static void WriteWinActive(PpuWindow w, uint8 data)
	{
		w.active[BG0] = (data & 1) != 0;
		w.active[BG1] = ((data >> 1) & 1) != 0;
		w.active[BG2] = ((data >> 2) & 1) != 0;
		w.active[BG3] = ((data >> 3) & 1) != 0;
		w.active[OBJ] = ((data >> 4) & 1) != 0;
		w.active[SFX] = ((data >> 5) & 1) != 0;
	}

	static void SetByte16(ref int32 v, int byteIndex, uint8 data)
	{
		uint32 raw = (uint32)v & 0xffff;
		int shift = byteIndex * 8;
		raw = (raw & ~(0xffU << shift)) | ((uint32)data << shift);
		v = (int32)(int16)raw;
	}

	public void WriteIO(uint32 address, uint8 data)
	{
		mGba.mCpu.mThread.Synchronize(mThread);
		switch (address)
		{
		// DISPCNT
		case 0x0400'0000:
			mBgMode = (uint32)(data & 7);
			mGameBoyColorMode = ((data >> 3) & 1) != 0;
			mBgFrame = (uint32)((data >> 4) & 1);
			mObjects.hblank = ((data >> 5) & 1) != 0;
			mObjects.mapping = ((data >> 6) & 1) != 0;
			mForceBlank[3] = ((data >> 7) & 1) != 0;
			for (int i < 4) mForceBlank[i] = mForceBlank[i] | (((data >> 7) & 1) != 0);
		case 0x0400'0001:
			mBg0.SetEnable((data & 1) != 0);
			mBg1.SetEnable(((data >> 1) & 1) != 0);
			mBg2.SetEnable(((data >> 2) & 1) != 0);
			mBg3.SetEnable(((data >> 3) & 1) != 0);
			mObjects.SetEnable(((data >> 4) & 1) != 0);
			mWindow0.enable = ((data >> 5) & 1) != 0;
			mWindow1.enable = ((data >> 6) & 1) != 0;
			mWindow2.enable = ((data >> 7) & 1) != 0;
			// outside window is enabled whenever any inside window is enabled
			mWindow3.enable = (data >> 5) != 0;

		// GRSWP
		case 0x0400'0002: mGreenSwap = (data & 1) != 0;
		case 0x0400'0003: return;

		// BGnCNT
		case 0x0400'0008: WriteBgCntLo(mBg0, data);
		case 0x0400'0009: WriteBgCntHi(mBg0, data, false);
		case 0x0400'000a: WriteBgCntLo(mBg1, data);
		case 0x0400'000b: WriteBgCntHi(mBg1, data, false);
		case 0x0400'000c: WriteBgCntLo(mBg2, data);
		case 0x0400'000d: WriteBgCntHi(mBg2, data, true);
		case 0x0400'000e: WriteBgCntLo(mBg3, data);
		case 0x0400'000f: WriteBgCntHi(mBg3, data, true);

		// BGnHOFS / BGnVOFS
		case 0x0400'0010: mBg0.hoffset = (mBg0.hoffset & 0x100) | data;
		case 0x0400'0011: mBg0.hoffset = (mBg0.hoffset & 0x0ff) | ((uint32)(data & 1) << 8);
		case 0x0400'0012: mBg0.voffset = (mBg0.voffset & 0x100) | data;
		case 0x0400'0013: mBg0.voffset = (mBg0.voffset & 0x0ff) | ((uint32)(data & 1) << 8);
		case 0x0400'0014: mBg1.hoffset = (mBg1.hoffset & 0x100) | data;
		case 0x0400'0015: mBg1.hoffset = (mBg1.hoffset & 0x0ff) | ((uint32)(data & 1) << 8);
		case 0x0400'0016: mBg1.voffset = (mBg1.voffset & 0x100) | data;
		case 0x0400'0017: mBg1.voffset = (mBg1.voffset & 0x0ff) | ((uint32)(data & 1) << 8);
		case 0x0400'0018: mBg2.hoffset = (mBg2.hoffset & 0x100) | data;
		case 0x0400'0019: mBg2.hoffset = (mBg2.hoffset & 0x0ff) | ((uint32)(data & 1) << 8);
		case 0x0400'001a: mBg2.voffset = (mBg2.voffset & 0x100) | data;
		case 0x0400'001b: mBg2.voffset = (mBg2.voffset & 0x0ff) | ((uint32)(data & 1) << 8);
		case 0x0400'001c: mBg3.hoffset = (mBg3.hoffset & 0x100) | data;
		case 0x0400'001d: mBg3.hoffset = (mBg3.hoffset & 0x0ff) | ((uint32)(data & 1) << 8);
		case 0x0400'001e: mBg3.voffset = (mBg3.voffset & 0x100) | data;
		case 0x0400'001f: mBg3.voffset = (mBg3.voffset & 0x0ff) | ((uint32)(data & 1) << 8);

		// BG2PA/PB/PC/PD
		case 0x0400'0020: SetByte16(ref mBg2.pa, 0, data);
		case 0x0400'0021: SetByte16(ref mBg2.pa, 1, data);
		case 0x0400'0022: SetByte16(ref mBg2.pb, 0, data);
		case 0x0400'0023: SetByte16(ref mBg2.pb, 1, data);
		case 0x0400'0024: SetByte16(ref mBg2.pc, 0, data);
		case 0x0400'0025: SetByte16(ref mBg2.pc, 1, data);
		case 0x0400'0026: SetByte16(ref mBg2.pd, 0, data);
		case 0x0400'0027: SetByte16(ref mBg2.pd, 1, data);

		// BG2X
		case 0x0400'0028: Bits28.Set(ref mBg2.x, 0, 8, data); mBg2.lx = mBg2.x;
		case 0x0400'0029: Bits28.Set(ref mBg2.x, 8, 8, data); mBg2.lx = mBg2.x;
		case 0x0400'002a: Bits28.Set(ref mBg2.x, 16, 8, data); mBg2.lx = mBg2.x;
		case 0x0400'002b: Bits28.Set(ref mBg2.x, 24, 4, (uint32)(data & 15)); mBg2.lx = mBg2.x;
		// BG2Y
		case 0x0400'002c: Bits28.Set(ref mBg2.y, 0, 8, data); mBg2.ly = mBg2.y;
		case 0x0400'002d: Bits28.Set(ref mBg2.y, 8, 8, data); mBg2.ly = mBg2.y;
		case 0x0400'002e: Bits28.Set(ref mBg2.y, 16, 8, data); mBg2.ly = mBg2.y;
		case 0x0400'002f: Bits28.Set(ref mBg2.y, 24, 4, (uint32)(data & 15)); mBg2.ly = mBg2.y;

		// BG3PA/PB/PC/PD
		case 0x0400'0030: SetByte16(ref mBg3.pa, 0, data);
		case 0x0400'0031: SetByte16(ref mBg3.pa, 1, data);
		case 0x0400'0032: SetByte16(ref mBg3.pb, 0, data);
		case 0x0400'0033: SetByte16(ref mBg3.pb, 1, data);
		case 0x0400'0034: SetByte16(ref mBg3.pc, 0, data);
		case 0x0400'0035: SetByte16(ref mBg3.pc, 1, data);
		case 0x0400'0036: SetByte16(ref mBg3.pd, 0, data);
		case 0x0400'0037: SetByte16(ref mBg3.pd, 1, data);

		// BG3X
		case 0x0400'0038: Bits28.Set(ref mBg3.x, 0, 8, data); mBg3.lx = mBg3.x;
		case 0x0400'0039: Bits28.Set(ref mBg3.x, 8, 8, data); mBg3.lx = mBg3.x;
		case 0x0400'003a: Bits28.Set(ref mBg3.x, 16, 8, data); mBg3.lx = mBg3.x;
		case 0x0400'003b: Bits28.Set(ref mBg3.x, 24, 4, (uint32)(data & 15)); mBg3.lx = mBg3.x;
		// BG3Y
		case 0x0400'003c: Bits28.Set(ref mBg3.y, 0, 8, data); mBg3.ly = mBg3.y;
		case 0x0400'003d: Bits28.Set(ref mBg3.y, 8, 8, data); mBg3.ly = mBg3.y;
		case 0x0400'003e: Bits28.Set(ref mBg3.y, 16, 8, data); mBg3.ly = mBg3.y;
		case 0x0400'003f: Bits28.Set(ref mBg3.y, 24, 4, (uint32)(data & 15)); mBg3.ly = mBg3.y;

		// WIN0H, WIN1H, WIN0V, WIN1V
		case 0x0400'0040: mWindow0.x2 = data;
		case 0x0400'0041: mWindow0.x1 = data;
		case 0x0400'0042: mWindow1.x2 = data;
		case 0x0400'0043: mWindow1.x1 = data;
		case 0x0400'0044: mWindow0.y2 = data;
		case 0x0400'0045: mWindow0.y1 = data;
		case 0x0400'0046: mWindow1.y2 = data;
		case 0x0400'0047: mWindow1.y1 = data;

		// WININ0, WININ1, WINOUT, WININ2
		case 0x0400'0048: WriteWinActive(mWindow0, data);
		case 0x0400'0049: WriteWinActive(mWindow1, data);
		case 0x0400'004a: WriteWinActive(mWindow3, data);
		case 0x0400'004b: WriteWinActive(mWindow2, data);

		// MOSAIC
		case 0x0400'004c:
			mMosaicWidth = (uint32)(data & 15);
			mMosaicHeight = (uint32)(data >> 4);
		case 0x0400'004d:
			mObjects.mosaicWidth = (uint32)(data & 15);
			mObjects.mosaicHeight = (uint32)(data >> 4);

		// BLDCNT
		case 0x0400'0050:
			mDac.blendAbove[BG0] = (data & 1) != 0;
			mDac.blendAbove[BG1] = ((data >> 1) & 1) != 0;
			mDac.blendAbove[BG2] = ((data >> 2) & 1) != 0;
			mDac.blendAbove[BG3] = ((data >> 3) & 1) != 0;
			mDac.blendAbove[OBJ] = ((data >> 4) & 1) != 0;
			mDac.blendAbove[SFX] = ((data >> 5) & 1) != 0;
			mDac.blendMode = (uint32)((data >> 6) & 3);
		case 0x0400'0051:
			mDac.blendBelow[BG0] = (data & 1) != 0;
			mDac.blendBelow[BG1] = ((data >> 1) & 1) != 0;
			mDac.blendBelow[BG2] = ((data >> 2) & 1) != 0;
			mDac.blendBelow[BG3] = ((data >> 3) & 1) != 0;
			mDac.blendBelow[OBJ] = ((data >> 4) & 1) != 0;
			mDac.blendBelow[SFX] = ((data >> 5) & 1) != 0;

		// BLDALPHA, BLDY
		case 0x0400'0052: mDac.blendEVA = (uint32)(data & 31);
		case 0x0400'0053: mDac.blendEVB = (uint32)(data & 31);
		case 0x0400'0054: mDac.blendEVY = (uint32)(data & 31);
		case 0x0400'0055: return;
		}
	}
}
