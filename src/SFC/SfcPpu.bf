// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
// Port of ares/sfc/ppu (accurate S-PPU1/S-PPU2 renderer, dot-by-dot) and ares/sfc/ppu/counter (PPUcounter).
using System;

namespace BeefEmu.SFC;

// PPUcounter emulates the H/V latch counters of the S-PPU2. Both the CPU and PPU keep their own copy.
class PpuCounter
{
	Sfc mSys;
	public delegate void() mScanline;

	bool mInterlace, mField;
	uint32 mVperiod, mHperiod, mVcounter, mHcounter;
	uint32 mLastVperiod, mLastHperiod;

	public this(Sfc sys) { mSys = sys; }
	public ~this() { delete mScanline; }

	[Inline] public bool Interlace() => mInterlace;
	[Inline] public bool Field() => mField;
	[Inline] public uint32 Vcounter() => mVcounter;
	[Inline] public uint32 Hcounter() => mHcounter;
	[Inline] public uint32 Hperiod() => mHperiod;

	[Inline] public void Tick()
	{
		mHcounter += 2; // increment by smallest unit of time.
		if (mHcounter == mHperiod)
		{
			mLastHperiod = mHperiod;
			mHcounter = 0;
			TickScanline();
		}
	}

	[Inline] public void Tick(uint32 clocks)
	{
		mHcounter += clocks;
		if (mHcounter >= mHperiod)
		{
			mLastHperiod = mHperiod;
			mHcounter -= mHperiod;
			TickScanline();
		}
	}

	void TickScanline()
	{
		if (++mVcounter == 128)
		{
			// interlace cannot be captured at V=0,H=0 as the CPU and PPU may be out of sync.
			mInterlace = mSys.mPpu.Interlace();
			if (mInterlace && !mField) mVperiod++;
		}

		if (mVcounter == mVperiod)
		{
			mLastVperiod = mVperiod;
			// this may be off by one until V=128
			mVperiod = !mSys.mPal ? 262 : 312;
			mVcounter = 0;
			mField = !mField;
		}

		mHperiod = 1364;
		// NTSC and PAL scanline rates would not match up with color clocks if every scanline were 1364 clocks.
		if (!mSys.mPal && !mInterlace && mField && mVcounter == 240) mHperiod -= 4;
		if (mSys.mPal && mInterlace && mField && mVcounter == 311) mHperiod += 4;
		if (mScanline != null) mScanline();
	}

	public uint32 Vcounter(uint32 offset)
	{
		if (offset <= mHcounter) return mVcounter;
		if (mVcounter > 0) return mVcounter - 1;
		return mLastVperiod - 1;
	}

	public uint32 Hcounter(uint32 offset)
	{
		if (offset <= mHcounter) return mHcounter - offset;
		return mHcounter + mLastHperiod - offset;
	}

	// one PPU dot = 4 CPU clocks. PPU dots 323 and 327 are 6 CPU clocks long.
	public uint32 Hdot()
	{
		if (mHperiod == 1360) return mHcounter >> 2;
		uint32 h = mHcounter;
		return (h - ((h > 1292) ? 2U : 0U) - ((h > 1310) ? 2U : 0U)) >> 2;
	}

	public void Reset()
	{
		mInterlace = false;
		mField = false;
		mVperiod = mLastVperiod = !mSys.mPal ? 262 : 312;
		mHperiod = mLastHperiod = 1364;
		mVcounter = 0;
		mHcounter = 0;
		mLastVperiod = 0;
		mLastHperiod = 0;
	}
}

struct PpuPixel
{
	public uint32 priority; // 0 = none (transparent)
	public uint32 palette;
	public uint32 paletteGroup;
}

class OamObject
{
	public uint32 x, y, character; // n9 n8 n8
	public bool nameselect, vflip, hflip;
	public uint32 priority, palette; // n2 n3
	public bool size;
}

struct BgTile
{
	public uint32 address;
	public uint32 character;
	public uint32 palette;
	public uint32 paletteGroup;
	public uint32 priority;
	public bool hmirror, vmirror;
	public uint32[4] data;
}

class PpuBg
{
	public const uint32 BPP2 = 0, BPP4 = 1, BPP8 = 2, Mode7 = 3, Inactive = 4;

	Ppu self;
	public uint32 id;

	// io
	public uint32 ioScreenSize, ioScreenAddress, ioTiledataAddress;
	public bool ioTileSize;
	public uint32 ioMode;
	public uint32[2] ioPriority;
	public bool ioAboveEnable, ioBelowEnable;
	public uint32 ioHoffset, ioVoffset;

	public PpuPixel outAbove, outBelow;

	// mosaic
	public bool mosEnable;
	public uint32 mosHcounter, mosHoffset;
	public PpuPixel mosPixel;

	// offset per tile
	public uint32 optHoffset, optVoffset;

	public BgTile[66] tiles;
	uint32 mRenderingIndex; // n7
	uint32 mPixelCounter;   // n3

	public this(Ppu ppu, uint32 id) { self = ppu; this.id = id; }

	public bool Hires() => self.mBgMode == 5 || self.mBgMode == 6;

	public void SetPrio(uint32 a, uint32 b) { ioPriority[0] = a; ioPriority[1] = b; }

	public void Frame() {}

	// H = 0
	public void Scanline()
	{
		mosHcounter = self.mMosSize;
		mosHoffset = 0;

		mRenderingIndex = 0;
		mPixelCounter = (ioHoffset & 7) << (Hires() ? 1 : 0) & 7;

		optHoffset = 0;
		optVoffset = 0;
	}

	// H = 56
	public void Begin()
	{
		// remove partial tile columns that have been scrolled offscreen
		for (int i < 4) tiles[0].data[i] = (tiles[0].data[i] >> (int)((mPixelCounter << 1))) & 0xffff;
	}

	public void FetchNameTable()
	{
		if (self.mCounter.Vcounter() == 0) return;

		int hires = Hires() ? 1 : 0;
		uint32 nameTableIndex = (self.mCounter.Hcounter() >> 5) << hires;
		int32 x = (int32)((self.mCounter.Hcounter() & ~31U) >> 2);

		uint32 hpixel = (uint32)x << hires;
		uint32 vpixel = self.mCounter.Vcounter();
		uint32 hscroll = ioHoffset;
		uint32 vscroll = ioVoffset;

		if (hires != 0)
		{
			hscroll <<= 1;
			if (self.mIoInterlace) vpixel = (vpixel << 1) | ((self.mCounter.Field() && !mosEnable) ? 1U : 0U);
		}
		if (mosEnable)
		{
			{ int sh = 0; if (hires != 0 && self.mIoInterlace) sh = 1; vpixel -= self.MosVoffset() << sh; }
		}

		bool repeated = false;
		while (true)
		{
			uint32 hoffset = hpixel + hscroll;
			uint32 voffset = vpixel + vscroll;

			if (self.mBgMode == 2 || self.mBgMode == 4 || self.mBgMode == 6)
			{
				uint32 hlookup = self.mBg3.optHoffset;
				uint32 vlookup = self.mBg3.optVoffset;
				int valid = (int)(13 + id);

				if (self.mBgMode == 4)
				{
					if (((hlookup >> valid) & 1) != 0)
					{
						if (((hlookup >> 15) & 1) == 0)
						{
							hoffset = hpixel + (hlookup & ~7U) + (hscroll & 7);
						}
						else
						{
							voffset = vpixel + vlookup;
						}
					}
				}
				else
				{
					if (((hlookup >> valid) & 1) != 0) hoffset = hpixel + (hlookup & ~7U) + (hscroll & 7);
					if (((vlookup >> valid) & 1) != 0) voffset = vpixel + vlookup;
				}
			}

			uint32 width = 256U << hires;
			uint32 hsize = width << (ioTileSize ? 1 : 0) << (int)(ioScreenSize & 1);
			uint32 vsize = width << (ioTileSize ? 1 : 0) << (int)((ioScreenSize >> 1) & 1);

			hoffset &= hsize - 1;
			voffset &= vsize - 1;

			uint32 vtiles = 3 + (ioTileSize ? 1U : 0U);
			uint32 htiles = hires == 0 ? vtiles : 4;

			uint32 htile = hoffset >> (int)htiles;
			uint32 vtile = voffset >> (int)vtiles;

			uint32 hscreen = (ioScreenSize & 1) != 0 ? 32U << 5 : 0;
			uint32 vscreen = (ioScreenSize & 2) != 0 ? 32U << (int)(5 + (ioScreenSize & 1)) : 0;

			uint32 offset = ((htile & 31) << 0) | ((vtile & 31) << 5);
			if ((htile & 0x20) != 0) offset += hscreen;
			if ((vtile & 0x20) != 0) offset += vscreen;
			offset &= 0xffff;

			uint32 address = (ioScreenAddress + offset) & 0xffff;
			uint32 attributes = self.Vram(address);

			var tile = ref tiles[nameTableIndex];
			tile.character = attributes & 0x3ff;
			tile.paletteGroup = (attributes >> 10) & 7;
			tile.priority = ioPriority[(attributes >> 13) & 1];
			tile.hmirror = ((attributes >> 14) & 1) != 0;
			tile.vmirror = ((attributes >> 15) & 1) != 0;

			if (htiles == 4 && ((hoffset & 8) != 0) != tile.hmirror) tile.character = (tile.character + 1) & 0x3ff;
			if (vtiles == 4 && ((voffset & 8) != 0) != tile.vmirror) tile.character = (tile.character + 16) & 0x3ff;

			uint32 characterMask = self.mVramMask >> (int)(3 + ioMode);
			uint32 characterIndex = ioTiledataAddress >> (int)(3 + ioMode);
			uint32 origin = (tile.character + characterIndex) & characterMask & 0xffff;

			if (tile.vmirror) voffset ^= 7;
			tile.address = ((origin << (int)(3 + ioMode)) + (voffset & 7)) & 0xffff;

			uint32 paletteOffset = self.mBgMode == 0 ? id << 5 : 0;
			uint32 paletteSize = 2U << (int)ioMode;
			tile.palette = (paletteOffset + (tile.paletteGroup << (int)paletteSize)) & 0xff;

			nameTableIndex++;
			if (hires != 0 && !repeated)
			{
				repeated = true;
				hpixel += 8;
				continue;
			}
			break;
		}
	}

	public void FetchOffset(uint32 y)
	{
		if (self.mCounter.Vcounter() == 0) return;

		uint32 characterIndex = self.mCounter.Hcounter() >> 5;
		uint32 x = characterIndex << 3;

		uint32 hoffset = x + (ioHoffset & ~7U);
		uint32 voffset = y + ioVoffset;

		uint32 vtiles = 3 + (ioTileSize ? 1U : 0U);
		uint32 htiles = !Hires() ? vtiles : 3;

		uint32 htile = hoffset >> (int)htiles;
		uint32 vtile = voffset >> (int)vtiles;

		uint32 hscreen = (ioScreenSize & 1) != 0 ? 32U << 5 : 0;
		uint32 vscreen = (ioScreenSize & 2) != 0 ? 32U << (int)(5 + (ioScreenSize & 1)) : 0;

		uint32 offset = ((htile & 31) << 0) | ((vtile & 31) << 5);
		if ((htile & 0x20) != 0) offset += hscreen;
		if ((vtile & 0x20) != 0) offset += vscreen;
		offset &= 0xffff;

		uint32 address = (ioScreenAddress + offset) & 0xffff;
		if (y == 0) optHoffset = self.Vram(address);
		if (y == 8) optVoffset = self.Vram(address);
	}

	public void FetchCharacter(uint32 index, bool half = false)
	{
		if (self.mCounter.Vcounter() == 0) return;

		uint32 characterIndex = ((self.mCounter.Hcounter() >> 5) << (Hires() ? 1 : 0)) + (half ? 1U : 0U);

		var tile = ref tiles[characterIndex];
		uint32 data = self.Vram((tile.address + (index << 3)) & 0xffff);

		// reverse bits so that the lowest bit is the left-most pixel
		if (!tile.hmirror)
		{
			data = ((data >> 4) & 0x0f0f) | ((data << 4) & 0xf0f0);
			data = ((data >> 2) & 0x3333) | ((data << 2) & 0xcccc);
			data = ((data >> 1) & 0x5555) | ((data << 1) & 0xaaaa);
		}

		// interleave two bitplanes for faster planar decoding later
		uint64 lo = (((uint64)(data & 0xff) * 0x0101010101010101UL & 0x8040201008040201UL) * 0x0102040810204081UL >> 49) & 0x5555;
		uint64 hi = (((uint64)((data >> 8) & 0xff) * 0x0101010101010101UL & 0x8040201008040201UL) * 0x0102040810204081UL >> 48) & 0xaaaa;
		tile.data[index] = (uint32)(lo | hi);
	}

	public void Run(bool below)
	{
		if (self.mCounter.Vcounter() == 0) return;

		bool hires = Hires();
		if (below)
		{
			outAbove.priority = 0;
			outBelow.priority = 0;
			if (!hires) return;
		}

		if (ioMode == Mode7) { RunMode7(); return; }

		var tile = ref tiles[mRenderingIndex];
		uint32 color = 0;
		if (ioMode >= BPP2) color |= tile.data[0] & 3;
		tile.data[0] >>= 2;
		if (ioMode >= BPP4) color |= (tile.data[1] & 3) << 2;
		tile.data[1] >>= 2;
		if (ioMode >= BPP8) color |= (tile.data[2] & 3) << 4;
		tile.data[2] >>= 2;
		if (ioMode >= BPP8) color |= (tile.data[3] & 3) << 6;
		tile.data[3] >>= 2;

		PpuPixel pixel = ?;
		pixel.priority = tile.priority;
		pixel.palette = color != 0 ? ((tile.palette + color) & 0xff) : 0;
		pixel.paletteGroup = tile.paletteGroup;
		mPixelCounter = (mPixelCounter + 1) & 7;
		if (mPixelCounter == 0) mRenderingIndex = (mRenderingIndex + 1) & 0x7f;

		uint32 x = (self.mCounter.Hcounter() - 56) >> 2;
		if (x == 0 && (!hires || below))
		{
			mosHcounter = self.mMosSize;
			mosPixel = pixel;
		}
		else if ((!hires || below) && (mosHcounter = (mosHcounter - 1) & 0xffff) == 0)
		{
			mosHcounter = self.mMosSize;
			mosPixel = pixel;
		}
		else if (mosEnable)
		{
			pixel = mosPixel;
		}
		if (!below) x++;
		if (pixel.palette == 0) return;

		if (!hires || !below) if (ioAboveEnable) outAbove = pixel;
		if (!hires || below) if (ioBelowEnable) outBelow = pixel;
	}

	// ---- mode7.cpp ----
	static int32 Clip(int32 n) => (n & 0x2000) != 0 ? (n | ~1023) : (n & 1023);
	static int32 Sext13(uint32 v) => (int32)((v & 0x1fff) << 19) >> 19;

	void RunMode7()
	{
		int32 a = (int32)(int16)self.mM7a;
		int32 b = (int32)(int16)self.mM7b;
		int32 c = (int32)(int16)self.mM7c;
		int32 d = (int32)(int16)self.mM7d;

		int32 hcenter = Sext13(self.mM7x);
		int32 vcenter = Sext13(self.mM7y);
		int32 hoffset = Sext13(self.mHoffsetMode7);
		int32 voffset = Sext13(self.mVoffsetMode7);

		uint32 x = mosHoffset;
		uint32 y = self.mCounter.Vcounter();
		if (self.mBg1.mosEnable) y -= self.MosVoffset(); // BG2 vertical mosaic uses BG1 mosaic enable

		if (!mosEnable)
		{
			mosHoffset += 1;
		}
		else if ((mosHcounter = (mosHcounter - 1) & 0xffff) == 0)
		{
			mosHcounter = self.mMosSize;
			mosHoffset += self.mMosSize;
		}

		if (self.mHflipMode7) x = 255 - x;
		if (self.mVflipMode7) y = 255 - y;

		// 13-bit sign extend: --s---nnnnnnnnnn -> ssssssnnnnnnnnnn
		int32 originX = ((a * Clip(hoffset - hcenter)) & ~63) + ((b * Clip(voffset - vcenter)) & ~63) + ((b * (int32)y) & ~63) + (hcenter << 8);
		int32 originY = ((c * Clip(hoffset - hcenter)) & ~63) + ((d * Clip(voffset - vcenter)) & ~63) + ((d * (int32)y) & ~63) + (vcenter << 8);

		int32 pixelX = (originX + a * (int32)x) >> 8;
		int32 pixelY = (originY + c * (int32)x) >> 8;
		uint32 paletteAddress = (((uint32)pixelY & 7) << 3) | ((uint32)pixelX & 7);

		uint32 tileX = ((uint32)pixelX >> 3) & 0x7f;
		uint32 tileY = ((uint32)pixelY >> 3) & 0x7f;
		uint32 tileAddress = (tileY << 7) | tileX;

		bool outOfBounds = ((pixelX | pixelY) & ~1023) != 0;

		uint32 tile = (self.mRepeatMode7 == 3 && outOfBounds) ? 0 : (self.Vram(tileAddress) & 0xff);
		uint32 palette = (self.mRepeatMode7 == 2 && outOfBounds) ? 0 : ((self.Vram((tile << 6) | paletteAddress) >> 8) & 0xff);

		uint32 priority = 0;
		if (id == 0)
		{
			priority = ioPriority[0];
		}
		else if (id == 1)
		{
			priority = ioPriority[(palette >> 7) & 1];
			palette &= 0x7f;
		}

		if (palette == 0) return;

		if (ioAboveEnable)
		{
			outAbove.priority = priority;
			outAbove.palette = palette;
			outAbove.paletteGroup = 0;
		}

		if (ioBelowEnable)
		{
			outBelow.priority = priority;
			outBelow.palette = palette;
			outBelow.paletteGroup = 0;
		}
	}

	public void Power()
	{
		ioScreenSize = 0; ioScreenAddress = 0; ioTiledataAddress = 0; ioTileSize = false;
		ioMode = 0; ioPriority[0] = 0; ioPriority[1] = 0;
		ioAboveEnable = false; ioBelowEnable = false; ioHoffset = 0; ioVoffset = 0;
		ioTiledataAddress = (self.Rnd() & 0x0f) << 12;
		ioScreenAddress = (self.Rnd() & 0xfc) << 8;
		ioScreenSize = self.Rnd() & 3;
		ioTileSize = (self.Rnd() & 1) != 0;
		ioAboveEnable = (self.Rnd() & 1) != 0;
		ioBelowEnable = (self.Rnd() & 1) != 0;
		ioHoffset = self.Rnd() & 0xffff;
		ioVoffset = self.Rnd() & 0xffff;

		outAbove = default;
		outBelow = default;

		mosEnable = false; mosHcounter = 0; mosHoffset = 0; mosPixel = default;
		mosEnable = (self.Rnd() & 1) != 0;
	}
}

class PpuObj
{
	Ppu self;

	public bool ioAboveEnable, ioBelowEnable, ioInterlace;
	public uint32 ioTiledataAddress, ioNameselect, ioBaseSize, ioFirstSprite;
	public uint32[4] ioPriority;
	public bool ioRangeOver, ioTimeOver;
	uint32 mLatchFirstSprite;

	struct Item { public bool valid; public uint32 index; }
	struct Tile { public bool valid; public uint32 x, priority, palette; public bool hflip; public uint32 data; }

	uint32 tx, ty;
	uint32 itemCount, tileCount;
	int active; // 0/1
	Item[64] item; // [2][32]
	Tile[68] tile; // [2][34]

	public PpuPixel outAbove, outBelow; // only priority and palette used

	public this(Ppu ppu) { self = ppu; }

	public void SetPrio(uint32 a, uint32 b, uint32 c, uint32 d) { ioPriority[0] = a; ioPriority[1] = b; ioPriority[2] = c; ioPriority[3] = d; }

	public void AddressReset()
	{
		self.mIoOamAddress = self.mIoOamBaseAddress;
		SetFirstSprite();
	}

	public void SetFirstSprite()
	{
		ioFirstSprite = 0;
		if (self.mIoOamPriority) ioFirstSprite = (self.mIoOamAddress >> 2) & 0x7f;
	}

	public void Frame()
	{
		ioTimeOver = false;
		ioRangeOver = false;
	}

	public void Scanline()
	{
		mLatchFirstSprite = ioFirstSprite;

		tx = 0;
		ty = self.mCounter.Vcounter();
		itemCount = 0;
		tileCount = 0;

		active = 1 - active;
		for (int n < 32) item[active * 32 + n].valid = false;
		for (int n < 34) tile[active * 34 + n].valid = false;

		if (ty == self.Vdisp() && !self.mIoDisplayDisable) AddressReset();
		if (ty >= self.Vdisp() - 1 || self.mIoDisplayDisable) return;
	}

	public void Evaluate(uint32 index)
	{
		if (self.mIoDisplayDisable) return;
		if (itemCount > 32) return;

		uint32 sprite = (mLatchFirstSprite + index) & 0x7f;
		if (!OnScanline(self.mOam[sprite])) return;
		self.mLatchOamAddress = sprite;

		if (itemCount++ < 32)
		{
			item[active * 32 + (int)itemCount - 1].valid = true;
			item[active * 32 + (int)itemCount - 1].index = sprite;
		}
	}

	bool OnScanline(OamObject sprite)
	{
		if (sprite.x > 256 && sprite.x + self.ObjWidth(sprite) - 1 < 512) return false;
		uint32 height = self.ObjHeight(sprite) >> (ioInterlace ? 1 : 0);
		// within<0,255>(sprite.y, height, t.y)
		int32 start = (int32)(sprite.y % 256);
		int32 idx = (int32)(ty % 256) - start;
		if (idx < 0) idx += 256;
		return idx < (int32)height;
	}

	public void Run()
	{
		outAbove.priority = 0;
		outBelow.priority = 0;

		int cur = 1 - active;
		uint32 x = tx++;

		for (int n < 34)
		{
			let t = ref tile[cur * 34 + n];
			if (!t.valid) break;

			int32 px = (int32)x - (int32)(((int32)(t.x << 23)) >> 23); // (i9)tile.x
			if ((px & ~7) != 0) continue;

			uint32 color = 0;
			int shift = t.hflip ? px : 7 - px;
			color += (t.data >> (shift + 0)) & 1;
			color += (t.data >> (shift + 7)) & 2;
			color += (t.data >> (shift + 14)) & 4;
			color += (t.data >> (shift + 21)) & 8;

			if (color != 0)
			{
				if (ioAboveEnable)
				{
					outAbove.palette = (t.palette + color) & 0xff;
					outAbove.priority = ioPriority[t.priority];
				}

				if (ioBelowEnable)
				{
					outBelow.palette = (t.palette + color) & 0xff;
					outBelow.priority = ioPriority[t.priority];
				}
			}
		}
	}

	public void Fetch()
	{
		for (int i = 31; i >= 0; i--)
		{
			if (!item[active * 32 + i].valid) continue;

			if (self.mIoDisplayDisable || self.mCounter.Vcounter() >= self.Vdisp() - 1)
			{
				self.StepN(8);
				continue;
			}

			FetchSprite(i);
		}

		ioRangeOver = ioRangeOver || itemCount > 32;
		ioTimeOver = ioTimeOver || tileCount > 34;
	}

	void FetchSprite(int i)
	{
		self.mLatchOamAddress = item[active * 32 + i].index;
		let sprite = self.mOam[self.mLatchOamAddress];

		uint32 tileWidth = self.ObjWidth(sprite) >> 3;
		int32 x = (int32)sprite.x;
		int32 y = (int32)((ty - sprite.y) & 255);
		if (ioInterlace) y <<= 1;

		if (sprite.vflip)
		{
			if (self.ObjWidth(sprite) == self.ObjHeight(sprite))
			{
				y = (int32)self.ObjHeight(sprite) - 1 - y;
			}
			else if (y < (int32)self.ObjWidth(sprite))
			{
				y = (int32)self.ObjWidth(sprite) - 1 - y;
			}
			else
			{
				y = (int32)self.ObjWidth(sprite) + ((int32)self.ObjWidth(sprite) - 1) - (y - (int32)self.ObjWidth(sprite));
			}
		}

		if (ioInterlace)
		{
			y = !sprite.vflip ? y + (self.mCounter.Field() ? 1 : 0) : y - (self.mCounter.Field() ? 1 : 0);
		}

		x &= 511;
		y &= 255;

		uint32 tiledataAddress = ioTiledataAddress;
		if (sprite.nameselect) tiledataAddress = (tiledataAddress + ((1 + ioNameselect) << 12)) & 0xffff;
		uint32 chrx = sprite.character & 15;
		uint32 chry = ((((sprite.character >> 4) & 15) + ((uint32)y >> 3)) & 15) << 4;

		for (uint32 txi = 0; txi < tileWidth; txi++)
		{
			uint32 sx = ((uint32)x + (txi << 3)) & 511;
			if (x != 256 && sx >= 256 && sx + 7 < 512) continue;
			if (tileCount++ >= 34) break;

			uint32 n = tileCount - 1;
			var t = ref tile[active * 34 + (int)n];
			t.valid = true;
			t.x = sx;
			t.priority = sprite.priority;
			t.palette = 128 + (sprite.palette << 4);
			t.hflip = sprite.hflip;

			uint32 mx = !sprite.hflip ? txi : tileWidth - 1 - txi;
			uint32 pos = tiledataAddress + ((chry + ((chrx + mx) & 15)) << 4);
			uint32 address = ((pos & 0xfff0) + ((uint32)y & 7)) & 0xffff;

			if (!self.mIoDisplayDisable)
				t.data = (t.data & 0xffff0000) | self.Vram(address + 0);
			self.StepN(4);

			if (!self.mIoDisplayDisable)
				t.data = (t.data & 0x0000ffff) | (self.Vram(address + 8) << 16);
			self.StepN(4);
		}
	}

	public void Power()
	{
		tx = 0;
		ty = 0;
		itemCount = 0;
		tileCount = 0;
		active = 0;
		for (int i < 64) { item[i].valid = false; item[i].index = 0; }
		for (int i < 68) { tile[i].valid = false; tile[i].x = 0; tile[i].priority = 0; tile[i].palette = 0; tile[i].hflip = false; tile[i].data = 0; }

		ioAboveEnable = (self.Rnd() & 1) != 0;
		ioBelowEnable = (self.Rnd() & 1) != 0;
		ioInterlace = (self.Rnd() & 1) != 0;

		ioBaseSize = self.Rnd() & 7;
		ioNameselect = self.Rnd() & 3;
		ioTiledataAddress = (self.Rnd() & 7) << 13;
		ioFirstSprite = 0;

		for (int i < 4) ioPriority[i] = 0;

		ioTimeOver = false;
		ioRangeOver = false;

		mLatchFirstSprite = 0;

		outAbove = default;
		outBelow = default;
	}
}

class PpuWindow
{
	Ppu self;

	public struct Layer
	{
		public bool oneInvert, oneEnable, twoInvert, twoEnable;
		public uint32 mask;
		public bool aboveEnable, belowEnable;
	}

	public Layer ioBg1, ioBg2, ioBg3, ioBg4, ioObj;

	// color window
	public bool colOneEnable, colOneInvert, colTwoEnable, colTwoInvert;
	public uint32 colMask, colAboveMask, colBelowMask;

	public uint32 ioOneLeft, ioOneRight, ioTwoLeft, ioTwoRight;

	public bool outAboveColorEnable, outBelowColorEnable;

	uint32 mX;
	bool mOneActive, mOneStopped, mTwoActive, mTwoStopped;

	public this(Ppu ppu) { self = ppu; }

	public void Scanline()
	{
		mX = 0;
		mOneActive = mOneStopped = false;
		mTwoActive = mTwoStopped = false;
	}

	public void Run()
	{
		if (mX == ioOneLeft) mOneActive = true;
		if (mX == ioTwoLeft) mTwoActive = true;
		bool one = mOneActive && !mOneStopped;
		bool two = mTwoActive && !mTwoStopped;

		if (mX == ioOneRight) mOneStopped = true;
		if (mX == ioTwoRight) mTwoStopped = true;
		mX++;

		if (Test(ioBg1.oneEnable, one != ioBg1.oneInvert, ioBg1.twoEnable, two != ioBg1.twoInvert, ioBg1.mask))
		{
			if (ioBg1.aboveEnable) self.mBg1.outAbove.priority = 0;
			if (ioBg1.belowEnable) self.mBg1.outBelow.priority = 0;
		}

		if (Test(ioBg2.oneEnable, one != ioBg2.oneInvert, ioBg2.twoEnable, two != ioBg2.twoInvert, ioBg2.mask))
		{
			if (ioBg2.aboveEnable) self.mBg2.outAbove.priority = 0;
			if (ioBg2.belowEnable) self.mBg2.outBelow.priority = 0;
		}

		if (Test(ioBg3.oneEnable, one != ioBg3.oneInvert, ioBg3.twoEnable, two != ioBg3.twoInvert, ioBg3.mask))
		{
			if (ioBg3.aboveEnable) self.mBg3.outAbove.priority = 0;
			if (ioBg3.belowEnable) self.mBg3.outBelow.priority = 0;
		}

		if (Test(ioBg4.oneEnable, one != ioBg4.oneInvert, ioBg4.twoEnable, two != ioBg4.twoInvert, ioBg4.mask))
		{
			if (ioBg4.aboveEnable) self.mBg4.outAbove.priority = 0;
			if (ioBg4.belowEnable) self.mBg4.outBelow.priority = 0;
		}

		if (Test(ioObj.oneEnable, one != ioObj.oneInvert, ioObj.twoEnable, two != ioObj.twoInvert, ioObj.mask))
		{
			if (ioObj.aboveEnable) self.mObj.outAbove.priority = 0;
			if (ioObj.belowEnable) self.mObj.outBelow.priority = 0;
		}

		bool value = Test(colOneEnable, one != colOneInvert, colTwoEnable, two != colTwoInvert, colMask);
		bool[4] array = .(true, value, !value, false);
		outAboveColorEnable = array[colAboveMask];
		outBelowColorEnable = array[colBelowMask];
	}

	bool Test(bool oneEnable, bool one, bool twoEnable, bool two, uint32 mask)
	{
		if (!oneEnable) return two && twoEnable;
		if (!twoEnable) return one;
		if (mask == 0) return one || two;
		if (mask == 1) return one && two;
		return ((one != two) ? 1 : 0) == 3 - (int)mask;
	}

	void RandLayer(ref Layer l)
	{
		l.oneEnable = (self.Rnd() & 1) != 0;
		l.oneInvert = (self.Rnd() & 1) != 0;
		l.twoEnable = (self.Rnd() & 1) != 0;
		l.twoInvert = (self.Rnd() & 1) != 0;
		l.mask = self.Rnd() & 3;
		l.aboveEnable = (self.Rnd() & 1) != 0;
		l.belowEnable = (self.Rnd() & 1) != 0;
	}

	public void Power()
	{
		RandLayer(ref ioBg1);
		RandLayer(ref ioBg2);
		RandLayer(ref ioBg3);
		RandLayer(ref ioBg4);
		RandLayer(ref ioObj);

		colOneEnable = (self.Rnd() & 1) != 0;
		colOneInvert = (self.Rnd() & 1) != 0;
		colTwoEnable = (self.Rnd() & 1) != 0;
		colTwoInvert = (self.Rnd() & 1) != 0;
		colMask = self.Rnd() & 3;
		colAboveMask = self.Rnd() & 3;
		colBelowMask = self.Rnd() & 3;

		ioOneLeft = self.Rnd() & 0xff;
		ioOneRight = self.Rnd() & 0xff;
		ioTwoLeft = self.Rnd() & 0xff;
		ioTwoRight = self.Rnd() & 0xff;

		outAboveColorEnable = false;
		outBelowColorEnable = false;

		Scanline();
	}
}

class PpuDac
{
	Ppu self;

	public bool ioDirectColor, ioBlendMode;
	public bool ioBg1Enable, ioBg2Enable, ioBg3Enable, ioBg4Enable, ioObjEnable, ioBackEnable;
	public bool ioColorHalve, ioColorMode;
	public uint32 ioColorRed, ioColorGreen, ioColorBlue;

	uint32 mAboveColor, mBelowColor; // n15
	bool mAboveColorEnable, mBelowColorEnable;
	bool mTransparent, mBlendMode, mColorHalve;

	int mLine = -1; // index into the pixel buffer, -1 = none

	public this(Ppu ppu) { self = ppu; }

	public void Scanline()
	{
		mLine = -1;

		uint32 vcounter = self.mCounter.Vcounter();
		if (!self.Overscan()) vcounter += 8;
		if (vcounter < 240)
		{
			int yScale = self.Interlace() ? 2 : 1;
			int line = (int)vcounter * yScale * 564;
			// PAL systems have additional vertical border
			if (self.mSys.mPal) line += (20 * yScale) * 564;
			if (self.Interlace() && self.mCounter.Field()) line += 564;

			// Offset for horizontal border
			line += self.mSys.mPal ? 22 : 26;
			mLine = line;
		}

		// the first hires pixel of each scanline is transparent
		mAboveColor = PaletteColor(0);
		mBelowColor = mAboveColor;

		mAboveColorEnable = false;
		mBelowColorEnable = false;

		mTransparent = true;
		mBlendMode = false;
		mColorHalve = ioColorHalve && !ioBlendMode && mAboveColorEnable;
	}

	public void Run()
	{
		if (self.mCounter.Vcounter() == 0) return;

		bool hires = self.mIoPseudoHires || self.mBgMode == 5 || self.mBgMode == 6;
		uint32 belowColor = Below(hires);
		uint32 aboveColor = Above();

		if (mLine < 0) return;
		self.mPixels[mLine++] = (self.mIoDisplayBrightness << 15) | (hires ? belowColor : aboveColor);
		self.mPixels[mLine++] = (self.mIoDisplayBrightness << 15) | aboveColor;
	}

	uint32 Below(bool hires)
	{
		if (self.mIoDisplayDisable || (!self.mIoOverscan && self.mCounter.Vcounter() >= 225)) return 0;

		uint32 priority = 0;
		if (self.mBg1.outBelow.priority != 0)
		{
			priority = self.mBg1.outBelow.priority;
			if (ioDirectColor && (self.mBgMode == 3 || self.mBgMode == 4 || self.mBgMode == 7))
			{
				mBelowColor = DirectColor(self.mBg1.outBelow.palette, self.mBg1.outBelow.paletteGroup);
			}
			else
			{
				mBelowColor = PaletteColor(self.mBg1.outBelow.palette);
			}
		}
		if (self.mBg2.outBelow.priority > priority)
		{
			priority = self.mBg2.outBelow.priority;
			mBelowColor = PaletteColor(self.mBg2.outBelow.palette);
		}
		if (self.mBg3.outBelow.priority > priority)
		{
			priority = self.mBg3.outBelow.priority;
			mBelowColor = PaletteColor(self.mBg3.outBelow.palette);
		}
		if (self.mBg4.outBelow.priority > priority)
		{
			priority = self.mBg4.outBelow.priority;
			mBelowColor = PaletteColor(self.mBg4.outBelow.palette);
		}
		if (self.mObj.outBelow.priority > priority)
		{
			priority = self.mObj.outBelow.priority;
			mBelowColor = PaletteColor(self.mObj.outBelow.palette);
		}
		mTransparent = priority == 0;
		if (mTransparent) mBelowColor = PaletteColor(0);

		if (!hires) return 0;
		if (!mBelowColorEnable) return mAboveColorEnable ? mBelowColor : 0;

		return Blend(
			mAboveColorEnable ? mBelowColor : 0,
			mBlendMode ? mAboveColor : FixedColor()
		);
	}

	uint32 Above()
	{
		if (self.mIoDisplayDisable || (!self.mIoOverscan && self.mCounter.Vcounter() >= 225)) return 0;

		uint32 priority = 0;
		if (self.mBg1.outAbove.priority != 0)
		{
			priority = self.mBg1.outAbove.priority;
			if (ioDirectColor && (self.mBgMode == 3 || self.mBgMode == 4 || self.mBgMode == 7))
			{
				mAboveColor = DirectColor(self.mBg1.outAbove.palette, self.mBg1.outAbove.paletteGroup);
			}
			else
			{
				mAboveColor = PaletteColor(self.mBg1.outAbove.palette);
			}
			mBelowColorEnable = ioBg1Enable;
		}
		if (self.mBg2.outAbove.priority > priority)
		{
			priority = self.mBg2.outAbove.priority;
			mAboveColor = PaletteColor(self.mBg2.outAbove.palette);
			mBelowColorEnable = ioBg2Enable;
		}
		if (self.mBg3.outAbove.priority > priority)
		{
			priority = self.mBg3.outAbove.priority;
			mAboveColor = PaletteColor(self.mBg3.outAbove.palette);
			mBelowColorEnable = ioBg3Enable;
		}
		if (self.mBg4.outAbove.priority > priority)
		{
			priority = self.mBg4.outAbove.priority;
			mAboveColor = PaletteColor(self.mBg4.outAbove.palette);
			mBelowColorEnable = ioBg4Enable;
		}
		if (self.mObj.outAbove.priority > priority)
		{
			priority = self.mObj.outAbove.priority;
			mAboveColor = PaletteColor(self.mObj.outAbove.palette);
			mBelowColorEnable = ioObjEnable && self.mObj.outAbove.palette >= 192;
		}
		if (priority == 0)
		{
			mAboveColor = PaletteColor(0);
			mBelowColorEnable = ioBackEnable;
		}

		if (!self.mWindow.outBelowColorEnable) mBelowColorEnable = false;
		mAboveColorEnable = self.mWindow.outAboveColorEnable;
		if (!mBelowColorEnable) return mAboveColorEnable ? mAboveColor : 0;

		if (ioBlendMode && mTransparent)
		{
			mBlendMode = false;
			mColorHalve = false;
		}
		else
		{
			mBlendMode = ioBlendMode;
			mColorHalve = ioColorHalve && mAboveColorEnable;
		}

		return Blend(
			mAboveColorEnable ? mAboveColor : 0,
			mBlendMode ? mBelowColor : FixedColor()
		);
	}

	uint32 Blend(uint32 x, uint32 y)
	{
		if (!ioColorMode) // add
		{
			if (!mColorHalve)
			{
				uint32 sum = x + y;
				uint32 carry = (sum - ((x ^ y) & 0x0421)) & 0x8420;
				return ((sum - carry) | (carry - (carry >> 5))) & 0x7fff;
			}
			else
			{
				return ((x + y - ((x ^ y) & 0x0421)) >> 1) & 0x7fff;
			}
		}
		else // sub
		{
			uint32 diff = x - y + 0x8420;
			uint32 borrow = (diff - ((x ^ y) & 0x8420)) & 0x8420;
			if (!mColorHalve)
			{
				return ((diff - borrow) & (borrow - (borrow >> 5))) & 0x7fff;
			}
			else
			{
				return ((((diff - borrow) & (borrow - (borrow >> 5))) & 0x7bde) >> 1) & 0x7fff;
			}
		}
	}

	uint32 PaletteColor(uint32 palette)
	{
		self.mLatchCgramAddress = palette;
		return self.mCgram[palette & 0xff];
	}

	uint32 DirectColor(uint32 palette, uint32 paletteGroup)
	{
		// palette = -------- BBGGGRRR; group = -------- -----bgr; output = 0BBb00GG Gg0RRRr0
		return ((palette << 7) & 0x6000) + ((paletteGroup << 10) & 0x1000)
			+ ((palette << 4) & 0x0380) + ((paletteGroup << 5) & 0x0040)
			+ ((palette << 2) & 0x001c) + ((paletteGroup << 1) & 0x0002);
	}

	uint32 FixedColor() => (ioColorRed << 0) | (ioColorGreen << 5) | (ioColorBlue << 10);

	public void Power()
	{
		ioBlendMode = (self.Rnd() & 1) != 0;
		ioDirectColor = (self.Rnd() & 1) != 0;
		ioColorMode = (self.Rnd() & 1) != 0;
		ioColorHalve = (self.Rnd() & 1) != 0;
		ioBg1Enable = (self.Rnd() & 1) != 0;
		ioBg2Enable = (self.Rnd() & 1) != 0;
		ioBg3Enable = (self.Rnd() & 1) != 0;
		ioBg4Enable = (self.Rnd() & 1) != 0;
		ioObjEnable = (self.Rnd() & 1) != 0;
		ioBackEnable = (self.Rnd() & 1) != 0;
		ioColorBlue = self.Rnd() & 31;
		ioColorGreen = self.Rnd() & 31;
		ioColorRed = self.Rnd() & 31;
	}
}

class Ppu : IThreadMain
{
	public Sfc mSys;
	public Thread mThread;
	public PpuCounter mCounter;

	// state
	bool mStInterlace, mStOverscan;
	uint32 mStVdisp; // n9

	public PpuBg mBg1, mBg2, mBg3, mBg4;
	public PpuObj mObj;
	public PpuWindow mWindow;
	public PpuDac mDac;

	// memory
	public uint16[] mVram = new uint16[65536] ~ delete _;
	public uint32 mVramMask = 0x7fff;
	public OamObject[128] mOam;
	public uint32[256] mCgram; // n15

	// ppu1/ppu2 version + mdr
	uint32 mPpu1Version, mPpu1Mdr, mPpu2Version, mPpu2Mdr;

	// latch
	uint32 mLatchVram;   // n16
	uint32 mLatchOam;    // n8
	uint32 mLatchCgram;  // n8
	uint32 mLatchBgofsPPU1; // n8
	uint32 mLatchBgofsPPU2; // n3
	uint32 mLatchMode7;  // n8
	bool mLatchCounters;
	uint32 mLatchHcounter, mLatchVcounter; // n1
	public uint32 mLatchOamAddress; // n10
	public uint32 mLatchCgramAddress; // n8

	// io
	public uint32 mIoDisplayBrightness; // n4
	public bool mIoDisplayDisable;
	public uint32 mIoOamBaseAddress, mIoOamAddress; // n10
	public bool mIoOamPriority;
	public uint32 mBgMode; // n3
	public bool mIoBgPriority;
	public uint32 mHoffsetMode7, mVoffsetMode7; // n16
	uint32 mIoVramIncrementSize; // n8
	uint32 mIoVramMapping;       // n2
	uint32 mIoVramIncrementMode; // n1
	uint32 mIoVramAddress;       // n16
	public bool mHflipMode7, mVflipMode7;
	public uint32 mRepeatMode7; // n2
	public uint32 mM7a, mM7b, mM7c, mM7d, mM7x, mM7y; // n16
	uint32 mIoCgramAddress; // n8
	uint32 mIoCgramAddressLatch; // n1
	public bool mIoInterlace, mIoOverscan, mIoPseudoHires, mIoExtbg;
	uint32 mIoHcounter, mIoVcounter; // n16

	// mosaic
	public uint32 mMosSize, mMosVcounter; // n5

	// output
	public uint32[] mPixels = new uint32[564 * 576] ~ delete _;
	public uint32[] mFrame = new uint32[512 * 448] ~ delete _;
	uint32[] mColorTable;

	uint32 mRandState = 0x1234abcd;

	public this(Sfc sys)
	{
		mSys = sys;
		mThread = new Thread(sys.mSched, this);
		mCounter = new PpuCounter(sys);
		for (int i < 128) mOam[i] = new OamObject();
		mBg1 = new PpuBg(this, 0);
		mBg2 = new PpuBg(this, 1);
		mBg3 = new PpuBg(this, 2);
		mBg4 = new PpuBg(this, 3);
		mObj = new PpuObj(this);
		mWindow = new PpuWindow(this);
		mDac = new PpuDac(this);
		for (int i < mFrame.Count) mFrame[i] = 0xff000000;
		BuildColorTable();
	}

	public ~this()
	{
		delete mThread;
		delete mCounter;
		for (int i < 128) delete mOam[i];
		delete mBg1; delete mBg2; delete mBg3; delete mBg4;
		delete mObj; delete mWindow; delete mDac;
		delete mColorTable;
	}

	public uint32 Rnd()
	{
		mRandState ^= mRandState << 13;
		mRandState ^= mRandState >> 17;
		mRandState ^= mRandState << 5;
		return mRandState;
	}

	public bool Interlace() => mStInterlace;
	public bool Overscan() => mStOverscan;
	public uint32 Vdisp() => mStVdisp;
	public uint32 Vram(uint32 address) => mVram[address & mVramMask];

	public uint32 ObjWidth(OamObject o)
	{
		if (!o.size)
		{
			uint32[8] width = .(8, 8, 8, 16, 16, 32, 16, 16);
			return width[mObj.ioBaseSize];
		}
		else
		{
			uint32[8] width = .(16, 32, 64, 32, 64, 64, 32, 32);
			return width[mObj.ioBaseSize];
		}
	}

	public uint32 ObjHeight(OamObject o)
	{
		if (!o.size)
		{
			if (mObj.ioInterlace && mObj.ioBaseSize >= 6) return 16; // hardware quirk
			uint32[8] height = .(8, 8, 8, 16, 16, 32, 32, 32);
			return height[mObj.ioBaseSize];
		}
		else
		{
			uint32[8] height = .(16, 32, 64, 32, 64, 64, 64, 32);
			return height[mObj.ioBaseSize];
		}
	}

	// mosaic
	bool MosEnable() => mBg1.mosEnable || mBg2.mosEnable || mBg3.mosEnable || mBg4.mosEnable;
	public uint32 MosVoffset() => (mMosSize - mMosVcounter) & 0xffffffff;

	void MosScanline()
	{
		if (mCounter.Vcounter() == 1)
		{
			mMosVcounter = MosEnable() ? mMosSize + 1 : 0;
		}
		if (mMosVcounter != 0 && (mMosVcounter = (mMosVcounter - 1) & 31) == 0)
		{
			mMosVcounter = MosEnable() ? mMosSize + 0 : 0;
		}
	}

	// ---- color.cpp ----
	static readonly uint8[32] GammaRamp = .(
		0x00, 0x01, 0x03, 0x06, 0x0a, 0x0f, 0x15, 0x1c,
		0x24, 0x2d, 0x37, 0x42, 0x4e, 0x5b, 0x69, 0x78,
		0x88, 0x90, 0x98, 0xa0, 0xa8, 0xb0, 0xb8, 0xc0,
		0xc8, 0xd0, 0xd8, 0xe0, 0xe8, 0xf0, 0xf8, 0xff);

	void BuildColorTable()
	{
		mColorTable = new uint32[1 << 19];
		for (uint32 color < (1U << 19))
		{
			uint32 r = (color >> 0) & 31;
			uint32 g = (color >> 5) & 31;
			uint32 b = (color >> 10) & 31;
			uint32 l = (color >> 15) & 15;

			// luma=0 is not 100% black; but it's much darker than normal linear scaling.
			double L = (1.0 + l) / 16.0 * (l != 0 ? 1.0 : 0.25);
			// deep black boost (ares default)
			uint64 R = (uint64)(L * GammaRamp[r] * 0x0101);
			uint64 G = (uint64)(L * GammaRamp[g] * 0x0101);
			uint64 B = (uint64)(L * GammaRamp[b] * 0x0101);
			mColorTable[color] = 0xff000000 | ((uint32)(R >> 8) << 16) | ((uint32)(G >> 8) << 8) | (uint32)(B >> 8);
		}
	}

	// ---- ppu.cpp ----
	public void Map()
	{
		mSys.mBus.Map(new (a, d) => ReadIO(a, d), new (a, d) => WriteIO(a, d), "00-3f,80-bf:2100-213f");
	}

	public void Power(bool reset)
	{
		mThread.Create(mSys.mCpuFrequency);
		mCounter.Reset();

		if (!reset)
		{
			for (int i < 65536) mVram[i] = (uint16)Rnd();
		}

		mPpu1Version = 1;
		mPpu1Mdr = 0xff;
		mPpu2Version = 3;
		mPpu2Mdr = 0xff;

		mVramMask = 0x7fff; // 64 KiB

		for (int i < 128)
		{
			let o = mOam[i];
			o.x = 0; o.y = 0; o.character = 0; o.nameselect = false; o.vflip = false; o.hflip = false;
			o.priority = 0; o.palette = 0; o.size = false;
		}

		if (!reset)
		{
			for (int i < 256) mCgram[i] = Rnd() & 0x7fff;
		}

		mLatchVram = Rnd() & 0xffff;
		mLatchOam = Rnd() & 0xff;
		mLatchCgram = Rnd() & 0xff;
		mLatchBgofsPPU1 = Rnd() & 0xff;
		mLatchBgofsPPU2 = Rnd() & 7;
		mLatchMode7 = Rnd() & 0xff;
		mLatchCounters = false;
		mLatchHcounter = 0;
		mLatchVcounter = 0;

		mLatchOamAddress = 0;
		mLatchCgramAddress = 0;

		// $2100 INIDISP
		mIoDisplayDisable = true;
		mIoDisplayBrightness = 0;

		// $2102 OAMADDL, $2103 OAMADDH
		mIoOamBaseAddress = Rnd() & 0x3fe;
		mIoOamAddress = Rnd() & 0x3ff;
		mIoOamPriority = (Rnd() & 1) != 0;

		// $2105 BGMODE
		mIoBgPriority = false;
		mBgMode = 0;

		// $210d BG1HOFS / $210e BG1VOFS
		mHoffsetMode7 = Rnd() & 0xffff;
		mVoffsetMode7 = Rnd() & 0xffff;

		// $2115 VMAIN
		mIoVramIncrementMode = 1; // random.bias(1)
		mIoVramMapping = Rnd() & 3;
		mIoVramIncrementSize = 1;

		// $2116 VMADDL/H
		mIoVramAddress = Rnd() & 0xffff;

		// $211a M7SEL
		mRepeatMode7 = Rnd() & 3;
		mVflipMode7 = (Rnd() & 1) != 0;
		mHflipMode7 = (Rnd() & 1) != 0;

		mM7a = Rnd() & 0xffff; mM7b = Rnd() & 0xffff; mM7c = Rnd() & 0xffff;
		mM7d = Rnd() & 0xffff; mM7x = Rnd() & 0xffff; mM7y = Rnd() & 0xffff;

		// $2121 CGADD
		mIoCgramAddress = Rnd() & 0xff;
		mIoCgramAddressLatch = Rnd() & 1;

		// $2133 SETINI
		mIoExtbg = (Rnd() & 1) != 0;
		if (!reset) mIoPseudoHires = (Rnd() & 1) != 0;
		mIoOverscan = false;
		mIoInterlace = false;

		// $213c OPHCT, $213d OPVCT
		mIoHcounter = 0;
		mIoVcounter = 0;

		if (!reset)
		{
			mMosSize = (Rnd() & 15) + 1;
			mMosVcounter = 0;
			mBg1.Power(); mBg2.Power(); mBg3.Power(); mBg4.Power();
			mObj.Power();
			mWindow.Power();
			mDac.Power();
		}

		UpdateVideoMode();
	}

	// ---- io.cpp ----
	public void LatchCounters()
	{
		mSys.mCpu.mThread.Synchronize(mThread);
		mIoHcounter = mCounter.Hdot();
		mIoVcounter = mCounter.Vcounter();
		mLatchCounters = true;
	}

	uint32 AddressVRAM()
	{
		uint32 address = mIoVramAddress;
		switch (mIoVramMapping)
		{
		case 0: return address;
		case 1: return (((address >> 8) & 0xff) << 8) | (((address >> 0) & 0x1f) << 3) | ((address >> 5) & 7);
		case 2: return (((address >> 9) & 0x7f) << 9) | (((address >> 0) & 0x3f) << 3) | ((address >> 6) & 7);
		default: return (((address >> 10) & 0x3f) << 10) | (((address >> 0) & 0x7f) << 3) | ((address >> 7) & 7);
		}
	}

	uint32 ReadVRAM()
	{
		if (!mIoDisplayDisable && mCounter.Vcounter() < Vdisp()) return 0x0000;
		uint32 address = AddressVRAM();
		return mVram[address & mVramMask];
	}

	void WriteVRAM(int byteIdx, uint32 data)
	{
		if (!mIoDisplayDisable && mCounter.Vcounter() < Vdisp()) return;
		uint32 address = AddressVRAM() & mVramMask;
		uint32 w = mVram[address];
		if (byteIdx == 0) w = (w & 0xff00) | (data & 0xff);
		else w = (w & 0x00ff) | ((data & 0xff) << 8);
		mVram[address] = (uint16)w;
	}

	uint32 OamRead(uint32 addressIn)
	{
		uint32 address = addressIn & 0x3ff;
		uint32 data;
		if ((address & 0x200) == 0)
		{
			uint32 n = (address >> 2) & 0x7f; // object#
			address &= 3;
			if (address == 0) return mOam[n].x & 0xff;
			if (address == 1) return mOam[n].y;
			if (address == 2) return mOam[n].character;
			data = 0;
			data |= mOam[n].nameselect ? 1U : 0U;
			data |= mOam[n].palette << 1;
			data |= mOam[n].priority << 4;
			data |= mOam[n].hflip ? 0x40U : 0U;
			data |= mOam[n].vflip ? 0x80U : 0U;
			return data;
		}

		uint32 n = (address & 31) << 2; // object#
		data = 0;
		data |= ((mOam[n + 0].x >> 8) & 1) << 0;
		data |= (mOam[n + 0].size ? 1U : 0U) << 1;
		data |= ((mOam[n + 1].x >> 8) & 1) << 2;
		data |= (mOam[n + 1].size ? 1U : 0U) << 3;
		data |= ((mOam[n + 2].x >> 8) & 1) << 4;
		data |= (mOam[n + 2].size ? 1U : 0U) << 5;
		data |= ((mOam[n + 3].x >> 8) & 1) << 6;
		data |= (mOam[n + 3].size ? 1U : 0U) << 7;
		return data;
	}

	void OamWrite(uint32 addressIn, uint32 data)
	{
		uint32 address = addressIn & 0x3ff;
		if ((address & 0x200) == 0)
		{
			uint32 n = (address >> 2) & 0x7f; // object#
			address &= 3;
			if (address == 0) { mOam[n].x = (mOam[n].x & 0x100) | (data & 0xff); return; }
			if (address == 1) { mOam[n].y = data & 0xff; return; }
			if (address == 2) { mOam[n].character = data & 0xff; return; }
			mOam[n].nameselect = (data & 1) != 0;
			mOam[n].palette = (data >> 1) & 7;
			mOam[n].priority = (data >> 4) & 3;
			mOam[n].hflip = (data & 0x40) != 0;
			mOam[n].vflip = (data & 0x80) != 0;
		}
		else
		{
			uint32 n = (address & 31) << 2; // object#
			mOam[n + 0].x = (mOam[n + 0].x & 0xff) | (((data >> 0) & 1) << 8);
			mOam[n + 0].size = ((data >> 1) & 1) != 0;
			mOam[n + 1].x = (mOam[n + 1].x & 0xff) | (((data >> 2) & 1) << 8);
			mOam[n + 1].size = ((data >> 3) & 1) != 0;
			mOam[n + 2].x = (mOam[n + 2].x & 0xff) | (((data >> 4) & 1) << 8);
			mOam[n + 2].size = ((data >> 5) & 1) != 0;
			mOam[n + 3].x = (mOam[n + 3].x & 0xff) | (((data >> 6) & 1) << 8);
			mOam[n + 3].size = ((data >> 7) & 1) != 0;
		}
	}

	uint32 ReadOAM(uint32 address)
	{
		if (!mIoDisplayDisable && mCounter.Vcounter() < Vdisp())
		{
			if ((address & 0x200) == 0) return OamRead(0x000 | (mLatchOamAddress << 2) | (address & 1));
			if ((address & 0x200) != 0) return OamRead(0x200 | (mLatchOamAddress >> 2));
		}
		return OamRead(address);
	}

	void WriteOAM(uint32 address, uint32 data)
	{
		if (!mIoDisplayDisable && mCounter.Vcounter() < Vdisp())
		{
			if ((address & 0x200) == 0) { OamWrite(0x000 | (mLatchOamAddress << 2) | (address & 1), data); return; }
			if ((address & 0x200) != 0) { OamWrite(0x200 | (mLatchOamAddress >> 2), data); return; }
		}
		OamWrite(address, data);
	}

	uint32 ReadCGRAM(int byteIdx, uint32 addressIn)
	{
		uint32 address = addressIn;
		if (!mIoDisplayDisable
			&& mCounter.Vcounter() > 0 && mCounter.Vcounter() < Vdisp()
			&& mCounter.Hcounter() >= 88 && mCounter.Hcounter() < 1096)
			address = mLatchCgramAddress;
		uint32 w = mCgram[address & 0xff];
		return byteIdx == 0 ? (w & 0xff) : ((w >> 8) & 0xff);
	}

	void WriteCGRAM(uint32 addressIn, uint32 data)
	{
		uint32 address = addressIn;
		if (!mIoDisplayDisable
			&& mCounter.Vcounter() > 0 && mCounter.Vcounter() < Vdisp()
			&& mCounter.Hcounter() >= 88 && mCounter.Hcounter() < 1096)
			address = mLatchCgramAddress;
		mCgram[address & 0xff] = data & 0x7fff;
	}

	uint8 ReadIO(uint32 addressIn, uint8 dataIn)
	{
		mSys.mCpu.mThread.Synchronize(mThread);
		uint32 data = dataIn;

		switch (addressIn & 0xffff)
		{
		case 0x2104, 0x2105, 0x2106, 0x2108, 0x2109, 0x210a, 0x2114, 0x2115,
			 0x2116, 0x2118, 0x2119, 0x211a, 0x2124, 0x2125, 0x2126, 0x2128,
			 0x2129, 0x212a:
			return (uint8)mPpu1Mdr;

		// MPYL
		case 0x2134:
			{
				uint32 result = (uint32)((int32)(int16)mM7a * (int32)(int8)(mM7b >> 8)) & 0xffffff;
				return (uint8)(mPpu1Mdr = result & 0xff);
			}
		// MPYM
		case 0x2135:
			{
				uint32 result = (uint32)((int32)(int16)mM7a * (int32)(int8)(mM7b >> 8)) & 0xffffff;
				return (uint8)(mPpu1Mdr = (result >> 8) & 0xff);
			}
		// MPYH
		case 0x2136:
			{
				uint32 result = (uint32)((int32)(int16)mM7a * (int32)(int8)(mM7b >> 8)) & 0xffffff;
				return (uint8)(mPpu1Mdr = (result >> 16) & 0xff);
			}
		// SLHV
		case 0x2137:
			{
				if ((mSys.mCpu.Pio() & 0x80) != 0) LatchCounters();
				return (uint8)data; // CPU MDR
			}
		// OAMDATAREAD
		case 0x2138:
			{
				uint32 a = mIoOamAddress;
				mIoOamAddress = (mIoOamAddress + 1) & 0x3ff;
				mPpu1Mdr = ReadOAM(a);
				mObj.SetFirstSprite();
				return (uint8)mPpu1Mdr;
			}
		// VMDATALREAD
		case 0x2139:
			{
				mPpu1Mdr = mLatchVram & 0xff;
				if (mIoVramIncrementMode == 0)
				{
					mLatchVram = ReadVRAM();
					mIoVramAddress = (mIoVramAddress + mIoVramIncrementSize) & 0xffff;
				}
				return (uint8)mPpu1Mdr;
			}
		// VMDATAHREAD
		case 0x213a:
			{
				mPpu1Mdr = (mLatchVram >> 8) & 0xff;
				if (mIoVramIncrementMode == 1)
				{
					mLatchVram = ReadVRAM();
					mIoVramAddress = (mIoVramAddress + mIoVramIncrementSize) & 0xffff;
				}
				return (uint8)mPpu1Mdr;
			}
		// CGDATAREAD
		case 0x213b:
			{
				uint32 l = mIoCgramAddressLatch;
				mIoCgramAddressLatch ^= 1;
				if (l == 0)
				{
					mPpu2Mdr = (mPpu2Mdr & 0x00) | ReadCGRAM(0, mIoCgramAddress);
				}
				else
				{
					uint32 a = mIoCgramAddress;
					mIoCgramAddress = (mIoCgramAddress + 1) & 0xff;
					mPpu2Mdr = (mPpu2Mdr & 0x80) | (ReadCGRAM(1, a) & 0x7f);
				}
				return (uint8)mPpu2Mdr;
			}
		// OPHCT
		case 0x213c:
			{
				uint32 l = mLatchHcounter;
				mLatchHcounter ^= 1;
				if (l == 0) mPpu2Mdr = (mPpu2Mdr & 0x00) | (mIoHcounter & 0xff);
				else mPpu2Mdr = (mPpu2Mdr & 0xfe) | ((mIoHcounter >> 8) & 1);
				return (uint8)mPpu2Mdr;
			}
		// OPVCT
		case 0x213d:
			{
				uint32 l = mLatchVcounter;
				mLatchVcounter ^= 1;
				if (l == 0) mPpu2Mdr = (mPpu2Mdr & 0x00) | (mIoVcounter & 0xff);
				else mPpu2Mdr = (mPpu2Mdr & 0xfe) | ((mIoVcounter >> 8) & 1);
				return (uint8)mPpu2Mdr;
			}
		// STAT77
		case 0x213e:
			{
				mPpu1Mdr = (mPpu1Mdr & ~0x0fU) | (mPpu1Version & 15);
				mPpu1Mdr &= ~0x20U;
				mPpu1Mdr = (mPpu1Mdr & ~0x40U) | (mObj.ioRangeOver ? 0x40U : 0U);
				mPpu1Mdr = (mPpu1Mdr & ~0x80U) | (mObj.ioTimeOver ? 0x80U : 0U);
				return (uint8)mPpu1Mdr;
			}
		// STAT78
		case 0x213f:
			{
				mLatchHcounter = 0;
				mLatchVcounter = 0;
				mPpu2Mdr = (mPpu2Mdr & ~0x0fU) | (mPpu2Version & 15);
				mPpu2Mdr = (mPpu2Mdr & ~0x10U) | (mSys.mPal ? 0x10U : 0U); // 0 = NTSC, 1 = PAL
				if ((mSys.mCpu.Pio() & 0x80) == 0)
				{
					mPpu2Mdr |= 0x40;
				}
				else
				{
					mPpu2Mdr = (mPpu2Mdr & ~0x40U) | (mLatchCounters ? 0x40U : 0U);
					mLatchCounters = false;
				}
				mPpu2Mdr = (mPpu2Mdr & ~0x80U) | (mCounter.Field() ? 0x80U : 0U);
				return (uint8)mPpu2Mdr;
			}
		default: break;
		}

		return (uint8)data;
	}

	void WriteIO(uint32 addressIn, uint8 dataIn)
	{
		mSys.mCpu.mThread.Synchronize(mThread);
		uint32 data = dataIn;

		switch (addressIn & 0xffff)
		{
		// INIDISP
		case 0x2100:
			if (mIoDisplayDisable && mCounter.Vcounter() == Vdisp()) mObj.AddressReset();
			mIoDisplayBrightness = data & 15;
			mIoDisplayDisable = (data & 0x80) != 0;
		// OBSEL
		case 0x2101:
			mObj.ioTiledataAddress = (data & 7) << 13;
			mObj.ioNameselect = (data >> 3) & 3;
			mObj.ioBaseSize = (data >> 5) & 7;
		// OAMADDL
		case 0x2102:
			mIoOamBaseAddress = (mIoOamBaseAddress & ~0x1feU) | ((data & 0xff) << 1);
			mObj.AddressReset();
		// OAMADDH
		case 0x2103:
			mIoOamBaseAddress = (mIoOamBaseAddress & ~0x200U) | ((data & 1) << 9);
			mIoOamPriority = (data & 0x80) != 0;
			mObj.AddressReset();
		// OAMDATA
		case 0x2104:
			{
				uint32 latchBit = mIoOamAddress & 1;
				uint32 address = mIoOamAddress;
				mIoOamAddress = (mIoOamAddress + 1) & 0x3ff;
				if (latchBit == 0) mLatchOam = data;
				if ((address & 0x200) != 0)
				{
					WriteOAM(address, data);
				}
				else if (latchBit == 1)
				{
					WriteOAM((address & ~1U) + 0, mLatchOam);
					WriteOAM((address & ~1U) + 1, data);
				}
				mObj.SetFirstSprite();
			}
		// BGMODE
		case 0x2105:
			mBgMode = data & 7;
			mIoBgPriority = (data & 8) != 0;
			mBg1.ioTileSize = (data & 0x10) != 0;
			mBg2.ioTileSize = (data & 0x20) != 0;
			mBg3.ioTileSize = (data & 0x40) != 0;
			mBg4.ioTileSize = (data & 0x80) != 0;
			UpdateVideoMode();
		// MOSAIC
		case 0x2106:
			{
				bool mosaicEnable = MosEnable();
				mBg1.mosEnable = (data & 1) != 0;
				mBg2.mosEnable = (data & 2) != 0;
				mBg3.mosEnable = (data & 4) != 0;
				mBg4.mosEnable = (data & 8) != 0;
				mMosSize = ((data >> 4) & 15) + 1;
				if (!mosaicEnable && MosEnable())
				{
					// mosaic vcounter is reloaded when mosaic becomes enabled
					mMosVcounter = mMosSize + 1;
				}
			}
		// BG1SC..BG4SC
		case 0x2107: mBg1.ioScreenSize = data & 3; mBg1.ioScreenAddress = ((data >> 2) & 0x3f) << 10;
		case 0x2108: mBg2.ioScreenSize = data & 3; mBg2.ioScreenAddress = ((data >> 2) & 0x3f) << 10;
		case 0x2109: mBg3.ioScreenSize = data & 3; mBg3.ioScreenAddress = ((data >> 2) & 0x3f) << 10;
		case 0x210a: mBg4.ioScreenSize = data & 3; mBg4.ioScreenAddress = ((data >> 2) & 0x3f) << 10;
		// BG12NBA
		case 0x210b:
			mBg1.ioTiledataAddress = (data & 15) << 12;
			mBg2.ioTiledataAddress = ((data >> 4) & 15) << 12;
		// BG34NBA
		case 0x210c:
			mBg3.ioTiledataAddress = (data & 15) << 12;
			mBg4.ioTiledataAddress = ((data >> 4) & 15) << 12;
		// BG1HOFS
		case 0x210d:
			mHoffsetMode7 = ((data << 8) | mLatchMode7) & 0xffff;
			mLatchMode7 = data;

			mBg1.ioHoffset = ((data << 8) | (mLatchBgofsPPU1 & ~7U) | (mLatchBgofsPPU2 & 7)) & 0xffff;
			mLatchBgofsPPU1 = data;
			mLatchBgofsPPU2 = data & 7;
		// BG1VOFS
		case 0x210e:
			mVoffsetMode7 = ((data << 8) | mLatchMode7) & 0xffff;
			mLatchMode7 = data;

			mBg1.ioVoffset = ((data << 8) | mLatchBgofsPPU1) & 0xffff;
			mLatchBgofsPPU1 = data;
		// BG2HOFS
		case 0x210f:
			mBg2.ioHoffset = ((data << 8) | (mLatchBgofsPPU1 & ~7U) | (mLatchBgofsPPU2 & 7)) & 0xffff;
			mLatchBgofsPPU1 = data;
			mLatchBgofsPPU2 = data & 7;
		// BG2VOFS
		case 0x2110:
			mBg2.ioVoffset = ((data << 8) | mLatchBgofsPPU1) & 0xffff;
			mLatchBgofsPPU1 = data;
		// BG3HOFS
		case 0x2111:
			mBg3.ioHoffset = ((data << 8) | (mLatchBgofsPPU1 & ~7U) | (mLatchBgofsPPU2 & 7)) & 0xffff;
			mLatchBgofsPPU1 = data;
			mLatchBgofsPPU2 = data & 7;
		// BG3VOFS
		case 0x2112:
			mBg3.ioVoffset = ((data << 8) | mLatchBgofsPPU1) & 0xffff;
			mLatchBgofsPPU1 = data;
		// BG4HOFS
		case 0x2113:
			mBg4.ioHoffset = ((data << 8) | (mLatchBgofsPPU1 & ~7U) | (mLatchBgofsPPU2 & 7)) & 0xffff;
			mLatchBgofsPPU1 = data;
			mLatchBgofsPPU2 = data & 7;
		// BG4VOFS
		case 0x2114:
			mBg4.ioVoffset = ((data << 8) | mLatchBgofsPPU1) & 0xffff;
			mLatchBgofsPPU1 = data;
		// VMAIN
		case 0x2115:
			{
				uint32[4] size = .(1, 32, 128, 128);
				mIoVramIncrementSize = size[data & 3];
				mIoVramMapping = (data >> 2) & 3;
				mIoVramIncrementMode = (data >> 7) & 1;
			}
		// VMADDL
		case 0x2116:
			mIoVramAddress = (mIoVramAddress & 0xff00) | (data & 0xff);
			mLatchVram = ReadVRAM();
		// VMADDH
		case 0x2117:
			mIoVramAddress = (mIoVramAddress & 0x00ff) | ((data & 0xff) << 8);
			mLatchVram = ReadVRAM();
		// VMDATAL
		case 0x2118:
			WriteVRAM(0, data);
			if (mIoVramIncrementMode == 0) mIoVramAddress = (mIoVramAddress + mIoVramIncrementSize) & 0xffff;
		// VMDATAH
		case 0x2119:
			WriteVRAM(1, data);
			if (mIoVramIncrementMode == 1) mIoVramAddress = (mIoVramAddress + mIoVramIncrementSize) & 0xffff;
		// M7SEL
		case 0x211a:
			mHflipMode7 = (data & 1) != 0;
			mVflipMode7 = (data & 2) != 0;
			mRepeatMode7 = (data >> 6) & 3;
		// M7A..M7Y
		case 0x211b: mM7a = ((data << 8) | mLatchMode7) & 0xffff; mLatchMode7 = data;
		case 0x211c: mM7b = ((data << 8) | mLatchMode7) & 0xffff; mLatchMode7 = data;
		case 0x211d: mM7c = ((data << 8) | mLatchMode7) & 0xffff; mLatchMode7 = data;
		case 0x211e: mM7d = ((data << 8) | mLatchMode7) & 0xffff; mLatchMode7 = data;
		case 0x211f: mM7x = ((data << 8) | mLatchMode7) & 0xffff; mLatchMode7 = data;
		case 0x2120: mM7y = ((data << 8) | mLatchMode7) & 0xffff; mLatchMode7 = data;
		// CGADD
		case 0x2121:
			mIoCgramAddress = data;
			mIoCgramAddressLatch = 0;
		// CGDATA
		case 0x2122:
			{
				uint32 l = mIoCgramAddressLatch;
				mIoCgramAddressLatch ^= 1;
				if (l == 0)
				{
					mLatchCgram = data;
				}
				else
				{
					uint32 a = mIoCgramAddress;
					mIoCgramAddress = (mIoCgramAddress + 1) & 0xff;
					WriteCGRAM(a, ((data & 0x7f) << 8) | mLatchCgram);
				}
			}
		// W12SEL
		case 0x2123:
			mWindow.ioBg1.oneInvert = (data & 1) != 0;
			mWindow.ioBg1.oneEnable = (data & 2) != 0;
			mWindow.ioBg1.twoInvert = (data & 4) != 0;
			mWindow.ioBg1.twoEnable = (data & 8) != 0;
			mWindow.ioBg2.oneInvert = (data & 0x10) != 0;
			mWindow.ioBg2.oneEnable = (data & 0x20) != 0;
			mWindow.ioBg2.twoInvert = (data & 0x40) != 0;
			mWindow.ioBg2.twoEnable = (data & 0x80) != 0;
		// W34SEL
		case 0x2124:
			mWindow.ioBg3.oneInvert = (data & 1) != 0;
			mWindow.ioBg3.oneEnable = (data & 2) != 0;
			mWindow.ioBg3.twoInvert = (data & 4) != 0;
			mWindow.ioBg3.twoEnable = (data & 8) != 0;
			mWindow.ioBg4.oneInvert = (data & 0x10) != 0;
			mWindow.ioBg4.oneEnable = (data & 0x20) != 0;
			mWindow.ioBg4.twoInvert = (data & 0x40) != 0;
			mWindow.ioBg4.twoEnable = (data & 0x80) != 0;
		// WOBJSEL
		case 0x2125:
			mWindow.ioObj.oneInvert = (data & 1) != 0;
			mWindow.ioObj.oneEnable = (data & 2) != 0;
			mWindow.ioObj.twoInvert = (data & 4) != 0;
			mWindow.ioObj.twoEnable = (data & 8) != 0;
			mWindow.colOneInvert = (data & 0x10) != 0;
			mWindow.colOneEnable = (data & 0x20) != 0;
			mWindow.colTwoInvert = (data & 0x40) != 0;
			mWindow.colTwoEnable = (data & 0x80) != 0;
		case 0x2126: mWindow.ioOneLeft = data;
		case 0x2127: mWindow.ioOneRight = data;
		case 0x2128: mWindow.ioTwoLeft = data;
		case 0x2129: mWindow.ioTwoRight = data;
		// WBGLOG
		case 0x212a:
			mWindow.ioBg1.mask = data & 3;
			mWindow.ioBg2.mask = (data >> 2) & 3;
			mWindow.ioBg3.mask = (data >> 4) & 3;
			mWindow.ioBg4.mask = (data >> 6) & 3;
		// WOBJLOG
		case 0x212b:
			mWindow.ioObj.mask = data & 3;
			mWindow.colMask = (data >> 2) & 3;
		// TM
		case 0x212c:
			mBg1.ioAboveEnable = (data & 1) != 0;
			mBg2.ioAboveEnable = (data & 2) != 0;
			mBg3.ioAboveEnable = (data & 4) != 0;
			mBg4.ioAboveEnable = (data & 8) != 0;
			mObj.ioAboveEnable = (data & 0x10) != 0;
		// TS
		case 0x212d:
			mBg1.ioBelowEnable = (data & 1) != 0;
			mBg2.ioBelowEnable = (data & 2) != 0;
			mBg3.ioBelowEnable = (data & 4) != 0;
			mBg4.ioBelowEnable = (data & 8) != 0;
			mObj.ioBelowEnable = (data & 0x10) != 0;
		// TMW
		case 0x212e:
			mWindow.ioBg1.aboveEnable = (data & 1) != 0;
			mWindow.ioBg2.aboveEnable = (data & 2) != 0;
			mWindow.ioBg3.aboveEnable = (data & 4) != 0;
			mWindow.ioBg4.aboveEnable = (data & 8) != 0;
			mWindow.ioObj.aboveEnable = (data & 0x10) != 0;
		// TSW
		case 0x212f:
			mWindow.ioBg1.belowEnable = (data & 1) != 0;
			mWindow.ioBg2.belowEnable = (data & 2) != 0;
			mWindow.ioBg3.belowEnable = (data & 4) != 0;
			mWindow.ioBg4.belowEnable = (data & 8) != 0;
			mWindow.ioObj.belowEnable = (data & 0x10) != 0;
		// CGWSEL
		case 0x2130:
			mDac.ioDirectColor = (data & 1) != 0;
			mDac.ioBlendMode = (data & 2) != 0;
			mWindow.colBelowMask = (data >> 4) & 3;
			mWindow.colAboveMask = (data >> 6) & 3;
		// CGADDSUB
		case 0x2131:
			mDac.ioBg1Enable = (data & 1) != 0;
			mDac.ioBg2Enable = (data & 2) != 0;
			mDac.ioBg3Enable = (data & 4) != 0;
			mDac.ioBg4Enable = (data & 8) != 0;
			mDac.ioObjEnable = (data & 0x10) != 0;
			mDac.ioBackEnable = (data & 0x20) != 0;
			mDac.ioColorHalve = (data & 0x40) != 0;
			mDac.ioColorMode = (data & 0x80) != 0;
		// COLDATA
		case 0x2132:
			if ((data & 0x20) != 0) mDac.ioColorRed = data & 31;
			if ((data & 0x40) != 0) mDac.ioColorGreen = data & 31;
			if ((data & 0x80) != 0) mDac.ioColorBlue = data & 31;
		// SETINI
		case 0x2133:
			mIoInterlace = (data & 1) != 0;
			mObj.ioInterlace = (data & 2) != 0;
			mIoOverscan = (data & 4) != 0;
			mIoPseudoHires = (data & 8) != 0;
			mIoExtbg = (data & 0x40) != 0;
			UpdateVideoMode();
		default: break;
		}
	}

	void UpdateVideoMode()
	{
		mStVdisp = !mIoOverscan ? 225 : 240;

		switch (mBgMode)
		{
		case 0:
			mBg1.ioMode = PpuBg.BPP2; mBg2.ioMode = PpuBg.BPP2; mBg3.ioMode = PpuBg.BPP2; mBg4.ioMode = PpuBg.BPP2;
			mBg1.SetPrio(8, 11);
			mBg2.SetPrio(7, 10);
			mBg3.SetPrio(2, 5);
			mBg4.SetPrio(1, 4);
			mObj.SetPrio(3, 6, 9, 12);
		case 1:
			mBg1.ioMode = PpuBg.BPP4; mBg2.ioMode = PpuBg.BPP4; mBg3.ioMode = PpuBg.BPP2; mBg4.ioMode = PpuBg.Inactive;
			if (mIoBgPriority)
			{
				mBg1.SetPrio(5, 8);
				mBg2.SetPrio(4, 7);
				mBg3.SetPrio(1, 10);
				mObj.SetPrio(2, 3, 6, 9);
			}
			else
			{
				mBg1.SetPrio(6, 9);
				mBg2.SetPrio(5, 8);
				mBg3.SetPrio(1, 3);
				mObj.SetPrio(2, 4, 7, 10);
			}
		case 2:
			mBg1.ioMode = PpuBg.BPP4; mBg2.ioMode = PpuBg.BPP4; mBg3.ioMode = PpuBg.Inactive; mBg4.ioMode = PpuBg.Inactive;
			mBg1.SetPrio(3, 7);
			mBg2.SetPrio(1, 5);
			mObj.SetPrio(2, 4, 6, 8);
		case 3:
			mBg1.ioMode = PpuBg.BPP8; mBg2.ioMode = PpuBg.BPP4; mBg3.ioMode = PpuBg.Inactive; mBg4.ioMode = PpuBg.Inactive;
			mBg1.SetPrio(3, 7);
			mBg2.SetPrio(1, 5);
			mObj.SetPrio(2, 4, 6, 8);
		case 4:
			mBg1.ioMode = PpuBg.BPP8; mBg2.ioMode = PpuBg.BPP2; mBg3.ioMode = PpuBg.Inactive; mBg4.ioMode = PpuBg.Inactive;
			mBg1.SetPrio(3, 7);
			mBg2.SetPrio(1, 5);
			mObj.SetPrio(2, 4, 6, 8);
		case 5:
			mBg1.ioMode = PpuBg.BPP4; mBg2.ioMode = PpuBg.BPP2; mBg3.ioMode = PpuBg.Inactive; mBg4.ioMode = PpuBg.Inactive;
			mBg1.SetPrio(3, 7);
			mBg2.SetPrio(1, 5);
			mObj.SetPrio(2, 4, 6, 8);
		case 6:
			mBg1.ioMode = PpuBg.BPP4; mBg2.ioMode = PpuBg.Inactive; mBg3.ioMode = PpuBg.Inactive; mBg4.ioMode = PpuBg.Inactive;
			mBg1.SetPrio(2, 5);
			mObj.SetPrio(1, 3, 4, 6);
		case 7:
			if (!mIoExtbg)
			{
				mBg1.ioMode = PpuBg.Mode7; mBg2.ioMode = PpuBg.Inactive; mBg3.ioMode = PpuBg.Inactive; mBg4.ioMode = PpuBg.Inactive;
				mBg1.ioPriority[0] = 2;
				mObj.SetPrio(1, 3, 4, 5);
			}
			else
			{
				mBg1.ioMode = PpuBg.Mode7; mBg2.ioMode = PpuBg.Mode7; mBg3.ioMode = PpuBg.Inactive; mBg4.ioMode = PpuBg.Inactive;
				mBg1.ioPriority[0] = 3;
				mBg2.SetPrio(1, 5);
				mObj.SetPrio(2, 4, 6, 7);
			}
		}
	}


	// ---- main.cpp ----
	public void StepN(int clocks)
	{
		var c = clocks >> 1;
		while (c-- > 0)
		{
			mCounter.Tick(2);
			mThread.Step(2);
			mThread.Synchronize(mSys.mCpu.mThread);
		}
	}

	[Inline] void StepOne()
	{
		mCounter.Tick(2);
		mThread.Step(2);
		mThread.Synchronize(mSys.mCpu.mThread);
	}

	void ConvertFrame()
	{
		// viewport (ares default: no overscan crop): x=26, y=9*yScale, w=512, h=224*yScale (NTSC)
		int yScale = mStInterlace ? 2 : 1;
		int x0 = mSys.mPal ? 22 : 26;
		int y0 = 9 * yScale;
		if (mSys.mPal)
		{
			y0 += 12 * yScale;
			if (!mIoOverscan) y0 += 8 * yScale;
		}
		for (int row < 448)
		{
			int srcRow = mStInterlace ? (y0 + row) : (y0 + (row >> 1));
			int src = srcRow * 564 + x0;
			if (src + 512 > mPixels.Count) break;
			int dst = row * 512;
			for (int col < 512)
				mFrame[dst + col] = mColorTable[mPixels[src + col] & 0x7ffff];
		}
	}

	public void Main()
	{
		if (mCounter.Vcounter() == 0)
		{
			mStInterlace = mIoInterlace;
			mStOverscan = mIoOverscan;
			mBg1.Frame(); mBg2.Frame(); mBg3.Frame(); mBg4.Frame();
			mObj.Frame();
		}

		MosScanline();
		mBg1.Scanline(); mBg2.Scanline(); mBg3.Scanline(); mBg4.Scanline();
		mObj.Scanline();
		mWindow.Scanline();
		mDac.Scanline();

		if (mCounter.Vcounter() == 240)
		{
			ConvertFrame();
			mSys.mSched.Exit();
		}

		if (mCounter.Vcounter() > 240)
		{
			StepN((int)mCounter.Hperiod());
			return;
		}

		for (uint32 c = 0; c < 1080; c += 2) Cycle(c);
		// H = 1080
		mObj.Fetch();
		// H = 1352 (max)
		StepN((int)(mCounter.Hperiod() - mCounter.Hcounter()));
	}

	void BackgroundFetch(int n)
	{
		switch (mBgMode)
		{
		case 0:
			switch (n)
			{
			case 0: mBg4.FetchNameTable();
			case 1: mBg3.FetchNameTable();
			case 2: mBg2.FetchNameTable();
			case 3: mBg1.FetchNameTable();
			case 4: mBg4.FetchCharacter(0);
			case 5: mBg3.FetchCharacter(0);
			case 6: mBg2.FetchCharacter(0);
			case 7: mBg1.FetchCharacter(0);
			}
		case 1:
			switch (n)
			{
			case 0: mBg3.FetchNameTable();
			case 1: mBg2.FetchNameTable();
			case 2: mBg1.FetchNameTable();
			case 3: mBg3.FetchCharacter(0);
			case 4: mBg2.FetchCharacter(0);
			case 5: mBg2.FetchCharacter(1);
			case 6: mBg1.FetchCharacter(0);
			case 7: mBg1.FetchCharacter(1);
			}
		case 2:
			switch (n)
			{
			case 0: mBg2.FetchNameTable();
			case 1: mBg1.FetchNameTable();
			case 2: mBg3.FetchOffset(0);
			case 3: mBg3.FetchOffset(8);
			case 4: mBg2.FetchCharacter(0);
			case 5: mBg2.FetchCharacter(1);
			case 6: mBg1.FetchCharacter(0);
			case 7: mBg1.FetchCharacter(1);
			}
		case 3:
			switch (n)
			{
			case 0: mBg2.FetchNameTable();
			case 1: mBg1.FetchNameTable();
			case 2: mBg2.FetchCharacter(0);
			case 3: mBg2.FetchCharacter(1);
			case 4: mBg1.FetchCharacter(0);
			case 5: mBg1.FetchCharacter(1);
			case 6: mBg1.FetchCharacter(2);
			case 7: mBg1.FetchCharacter(3);
			}
		case 4:
			switch (n)
			{
			case 0: mBg2.FetchNameTable();
			case 1: mBg1.FetchNameTable();
			case 2: mBg3.FetchOffset(0);
			case 3: mBg2.FetchCharacter(0);
			case 4: mBg1.FetchCharacter(0);
			case 5: mBg1.FetchCharacter(1);
			case 6: mBg1.FetchCharacter(2);
			case 7: mBg1.FetchCharacter(3);
			}
		case 5:
			switch (n)
			{
			case 0: mBg2.FetchNameTable();
			case 1: mBg1.FetchNameTable();
			case 2: mBg2.FetchCharacter(0, false);
			case 3: mBg2.FetchCharacter(0, true);
			case 4: mBg1.FetchCharacter(0, false);
			case 5: mBg1.FetchCharacter(1, false);
			case 6: mBg1.FetchCharacter(0, true);
			case 7: mBg1.FetchCharacter(1, true);
			}
		case 6:
			switch (n)
			{
			case 0: mBg2.FetchNameTable();
			case 1: mBg1.FetchNameTable();
			case 2: mBg3.FetchOffset(0);
			case 3: mBg3.FetchOffset(8);
			case 4: mBg1.FetchCharacter(0, false);
			case 5: mBg1.FetchCharacter(1, false);
			case 6: mBg1.FetchCharacter(0, true);
			case 7: mBg1.FetchCharacter(1, true);
			}
		default:
			// mode 7 is handled separately by mode7.cpp
			break;
		}
	}

	void Cycle(uint32 c)
	{
		if (c <= 1016 && (c % 8) == 0) mObj.Evaluate(mCounter.Hcounter() >> 3);
		if (c <= 1054 && (c % 4) == 0) BackgroundFetch((int)((c / 4) & 7));
		if (c == 56)
		{
			mBg1.Begin(); mBg2.Begin(); mBg3.Begin(); mBg4.Begin();
		}
		if (c >= 56 && c <= 1078 && ((c - 56) % 4) == 0)
		{
			mBg1.Run(true); mBg2.Run(true); mBg3.Run(true); mBg4.Run(true);
		}
		if (c >= 56 && c <= 1078 && ((c - 56) % 4) == 2)
		{
			mBg1.Run(false); mBg2.Run(false); mBg3.Run(false); mBg4.Run(false);
			mObj.Run();
			mWindow.Run();
			mDac.Run();
		}
		StepOne();
	}
}
