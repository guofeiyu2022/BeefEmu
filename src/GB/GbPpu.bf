// Ported from ares (ISC license), ares/gb/ppu/*
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
//
// ares' PPU::main() is a coroutine made of step(n) calls. Here it is a resumable state machine: Tick() runs
// one "step body" (what step(1) does) and, when a segment of step()s has been used up, first runs the code
// that sat between two step() calls in main() (Advance()). The yield point of ares' step() is after the
// clock was advanced, which is where a Tick() ends.
using System;

namespace BeefEmu.GB;

struct GbPpuStatus
{
	public bool irq; // STAT IRQ line
	public uint16 lx; // n9, 0~455

	// $ff40 LCDC
	public bool bgEnable; // DMG: BG enable; CGB: BG priority
	public bool obEnable;
	public bool obSize;
	public bool bgTilemapSelect;
	public bool bgTiledataSelect;
	public bool windowDisplayEnable;
	public bool windowTilemapSelect;
	public bool displayEnable;

	// $ff41 STAT
	public int mode; // 0 = Hblank, 1 = Vblank, 2 = OAM search, 3 = LCD transfer
	public bool interruptHblank, interruptVblank, interruptOAM, interruptLYC;

	public uint8 scy, scx, ly, lyc;

	// $ff46 DMA
	public uint8 dmaBank;
	public bool dmaActive;
	public uint16 dmaClock; // n10

	public uint8 wy, wx;

	// $ff4f VBK
	public int vramBank;

	// $ff68 BGPI, $ff6a OBPI
	public int bgpi; // n6
	public bool bgpiIncrement;
	public int obpi; // n8
	public bool obpiIncrement;
}

struct GbPpuLatch
{
	public bool displayEnable;
	public bool windowDisplayEnable;
	public uint8 wx, wy;
}

struct GbPixel
{
	public int color; // n15
	public int palette;
	public bool priority;
}

struct GbSprite
{
	public int x, y;
	public int tile, attributes;
	public int tiledata;
}

struct GbBackground
{
	public int attributes;
	public int tiledata;
}

class GbPpu
{
	enum Seg
	{
		New,
		Off,       // display disabled: one whole frame of nothing
		FirstA,    // first line after LCD enable: 72 + 172 + rest
		FirstB,
		FirstC,
		OamScan,   // 80
		Pixels,    // 160, one pixel per clock
		Pad,       // 12
		Hblank,    // rest of the line
		Vblank     // 456
	}

	public Gb mGb;
	public GbCpu mCpu;
	public GbThread mTh;

	public uint8[] mVram = new uint8[16 * 1024] ~ delete _; // GB = 8KB, GBC = 16KB
	uint32 mVramMask;
	public uint8[] mOam = new uint8[256] ~ delete _;
	public uint8[] mBgp = new uint8[4] ~ delete _;
	public uint8[] mObp = new uint8[8] ~ delete _;
	public uint16[] mBgpd = new uint16[32] ~ delete _;
	public uint16[] mObpd = new uint16[32] ~ delete _;

	public GbPpuStatus mStatus;
	public GbPpuLatch mLatch;
	uint32 mHistory; // n10: mode history, 5 x 2-bit
	GbPixel mBg, mOb;
	GbSprite[10] mSprite;
	int mSprites; // 0-9
	int mPx; // 0-159
	GbBackground mBackground, mWindow;

	// the picture
	public uint32[] mFrame = new uint32[160 * 144] ~ delete _;
	public uint32[4] mDmgPalette;
	uint32[] mCgbColors = new uint32[32768] ~ delete _;
	public int mFrames;

	Seg mSeg = .New;
	int mLeft;

	public this(Gb gb)
	{
		mGb = gb;
		// "Game Boy" monochrome palette of ares (PPU::colorGameBoy)
		uint8[12] mono = .(0xae, 0xd9, 0x27, 0x58, 0xa0, 0x28, 0x20, 0x62, 0x29, 0x1a, 0x45, 0x2a);
		for (int i < 4)
			mDmgPalette[i] = 0xff000000 | ((uint32)mono[i * 3] << 16) | ((uint32)mono[i * 3 + 1] << 8) | mono[i * 3 + 2];

		// colorGameBoyColor() with color emulation on
		for (int c < 32768)
		{
			int r = c & 31, g = (c >> 5) & 31, b = (c >> 10) & 31;
			int R = Math.Min(960, r * 26 + g * 4 + b * 2);
			int G = Math.Min(960, g * 24 + b * 8);
			int B = Math.Min(960, r * 6 + g * 4 + b * 22);
			// image::normalize(v, 10, 16) then the high byte
			uint32 R8 = (uint32)(((R << 10) | R) >> 12);
			uint32 G8 = (uint32)(((G << 10) | G) >> 12);
			uint32 B8 = (uint32)(((B << 10) | B) >> 12);
			mCgbColors[c] = 0xff000000 | (R8 << 16) | (G8 << 8) | B8;
		}
	}

	// ---- ppu.cpp -------------------------------------------------------------------------------

	public void Power()
	{
		mTh.uniqueID = 2;
		mTh.SetFrequency(4 * 1024 * 1024);
		mTh.clock = 0;
		Restart();

		mVramMask = mGb.mCgb ? 0x3fff : 0x1fff;
		for (int i < mVram.Count) mVram[i] = 0;
		for (int i < mOam.Count) mOam[i] = 0;
		for (int i < 160) mOam[i] = 0;
		for (int i < 4) mBgp[i] = 0;
		for (int i < 8) mObp[i] = 3;
		for (int i < 32) { mBgpd[i] = 0; mObpd[i] = 0; }

		mStatus = default;
		mLatch = default;
		mHistory = 0;
		mBg = default;
		mOb = default;
		for (int i < 10) mSprite[i] = default;
		mSprites = 0;
		mBackground = default;
		mWindow = default;

		uint32 white = mGb.mCgb ? mCgbColors[0x7fff] : mDmgPalette[0];
		for (int i < mFrame.Count) mFrame[i] = white;
	}

	// start in the middle of the last line of a frame with the LCD running, like a boot ROM leaves it
	public void PostBootStart()
	{
		mStatus.ly = 153;
		mStatus.lx = 448;
		mStatus.mode = 1;
		mHistory = 0x155;
		mSeg = .Vblank;
		mLeft = 8;
	}

	// restart main() from its entry point, keeping the thread clock (display enable/disable)
	public void Restart()
	{
		mSeg = .New;
		mLeft = 0;
	}

	public void RunThread()
	{
		let cpuTh = &mCpu.mTh;
		repeat
		{
			Tick();
		}
		while (!(cpuTh.clock < mTh.clock));
	}

	void Tick()
	{
		while (mLeft == 0) Advance();
		if (mSeg == .Pixels) Run();
		StepBody();
		mLeft--;
	}

	// the code of main() between two groups of step() calls
	void Advance()
	{
		switch (mSeg)
		{
		case .New:
			{
				if (!mStatus.displayEnable || mCpu.mStop)
				{
					mSeg = .Off;
					mLeft = 456 * 154;
					return;
				}

				mStatus.lx = 0;

				if (mStatus.ly == 0) mLatch.wy = 0;

				if (mLatch.displayEnable && mStatus.ly == 0)
				{
					SetMode(0);
					mSeg = .FirstA;
					mLeft = 72;
				}
				else if (mStatus.ly <= 143)
				{
					SetMode(2);
					Scanline();
					mSeg = .OamScan;
					mLeft = 80;
				}
				else
				{
					SetMode(1);
					mSeg = .Vblank;
					mLeft = 456;
				}
			}
		case .Off:
			{
				// screen->frame(); scheduler.exit(Event::Frame); main() returns and starts over
				EndFrame();
				mSeg = .New;
			}
		case .FirstA:
			SetMode(3);
			mSeg = .FirstB;
			mLeft = 172;
		case .FirstB:
			SetMode(0);
			mSeg = .FirstC;
			mLeft = 456 - 8 - mStatus.lx;
		case .FirstC:
			EndLine();
		case .OamScan:
			{
				mLatch.windowDisplayEnable = mStatus.windowDisplayEnable;
				mLatch.wx = mStatus.wx;

				if (mStatus.ly >= mStatus.wy && mStatus.wx < 7) mLatch.wy++;

				SetMode(3);
				mSeg = .Pixels;
				mLeft = 160;
			}
		case .Pixels:
			mSeg = .Pad;
			mLeft = 12;
		case .Pad:
			SetMode(0);
			mSeg = .Hblank;
			mLeft = 456 - mStatus.lx;
		case .Hblank, .Vblank:
			EndLine();
		}
	}

	void EndLine()
	{
		mStatus.ly++;

		if (mStatus.ly == 144)
		{
			mCpu.Raise(GbCpu.IrqVblank);
			EndFrame();

			mLatch.displayEnable = false;
		}

		if (mStatus.ly == 154)
		{
			mStatus.ly = 0;
		}
		mSeg = .New;
	}

	void EndFrame()
	{
		mFrames++;
		mGb.mFrameDone = true;
	}

	void SetMode(int mode)
	{
		if (mode == 0) mCpu.HblankIn();
		if (mode != 0) mCpu.HblankOut();
		mStatus.mode = mode;
	}

	void Stat()
	{
		if (!mStatus.displayEnable) return;

		bool irq = mStatus.irq;

		mStatus.irq = mStatus.interruptHblank && mStatus.mode == 0;
		mStatus.irq |= mStatus.interruptVblank && mStatus.mode == 1;
		mStatus.irq |= mStatus.interruptOAM && TriggerOAM();
		mStatus.irq |= mStatus.interruptLYC && CompareLYC();

		if (!irq && mStatus.irq) mCpu.Raise(GbCpu.IrqStat);
	}

	// the body of step(1)
	void StepBody()
	{
		mHistory = ((mHistory << 2) | (uint32)mStatus.mode) & 0x3ff;
		Stat();
		if (mStatus.dmaActive)
		{
			uint32 hi = mStatus.dmaClock;
			mStatus.dmaClock = (uint16)((mStatus.dmaClock + 1) & 0x3ff);
			bool dbl = mCpu.mStatus.speedDouble;
			uint32 lo = hi & (dbl ? 1U : 3U);
			hi >>= dbl ? 1 : 2;
			if (lo == 0)
			{
				if (hi == 0)
				{
					// warm-up
				}
				else if (hi == 161)
				{
					// cool-down; disable
					mStatus.dmaActive = false;
				}
				else
				{
					uint32 bank = mStatus.dmaBank;
					if (bank == 0xfe) bank = 0xde; // OAM DMA cannot reference OAM, I/O, or HRAM:
					if (bank == 0xff) bank = 0xdf; // it accesses HRAM instead.
					uint8 data = mGb.BusRead((uint16)(bank << 8 | (hi - 1)));
					mOam[hi - 1] = data;
				}
			}
		}

		mStatus.lx = (uint16)((mStatus.lx + 1) & 0x1ff);
		mTh.Step(1);
	}

	// flips 2bpp tiledata line horizontally
	int HFlip(int tiledata)
	{
		return (tiledata >> 7 & 0x0101)
			| (tiledata >> 5 & 0x0202)
			| (tiledata >> 3 & 0x0404)
			| (tiledata >> 1 & 0x0808)
			| (tiledata << 1 & 0x1010)
			| (tiledata << 3 & 0x2020)
			| (tiledata << 5 & 0x4040)
			| (tiledata << 7 & 0x8080);
	}

	// ---- timing.cpp ----------------------------------------------------------------------------

	bool CanAccessVRAM()
	{
		if (!mStatus.displayEnable) return true;
		if (((mHistory >> 4) & 3) == 3) return false;
		if (((mHistory >> 4) & 3) == 2 && (mStatus.lx >> 2) == 20) return false;
		return true;
	}

	bool CanAccessOAM()
	{
		if (!mStatus.displayEnable) return true;
		if (mStatus.dmaActive && mStatus.dmaClock >= 8) return false;
		if (((mHistory >> 4) & 3) == 2) return false;
		if (((mHistory >> 4) & 3) == 3) return false;
		if (mStatus.ly != 0 && (mStatus.lx >> 2) == 0) return false;
		return true;
	}

	bool CompareLYC()
	{
		int ly = mStatus.ly;
		int lyc = mStatus.lyc;

		if (!mGb.mCgb || !mCpu.mStatus.cgbMode)
		{
			int lx = mStatus.lx >> 2;
			if (ly != 0 && lx == 0) return false;
			if (ly == 153 && lx == 2) return false;
			if (ly == 153 && lx >= 3) return lyc == 0;
			return lyc == ly;
		}

		if (mCpu.LowSpeed)
		{
			int lx = mStatus.lx >> 2;
			if (ly == 153 && lx >= 1) return lyc == 0;
		}

		if (mCpu.HighSpeed)
		{
			int lx = mStatus.lx >> 1;
			if (ly != 0 && lx == 0) return lyc == ly - 1;
			if (ly == 153 && lx >= 8) return lyc == 0;
		}

		return lyc == ly;
	}

	uint8 GetLY()
	{
		int ly = mStatus.ly;

		if (!mGb.mCgb || !mCpu.mStatus.cgbMode)
		{
			int lx = mStatus.lx >> 2;
			if (ly == 153 && lx >= 1) return 0;
			return (uint8)ly;
		}

		if (mCpu.LowSpeed)
		{
			int lx = mStatus.lx >> 2;
			if (ly != 153 && lx >= 113)
			{
				int[8] pattern = .(0, 0, 2, 0, 4, 4, 6, 0);
				if ((ly & 15) != 0xf)
				{
					ly = (ly & ~7) | pattern[ly & 7];
				}
				else
				{
					ly = (ly & 0x8f) | (pattern[(ly >> 4) & 7] << 4);
				}
				return (uint8)ly;
			}
			if (ly == 153 && lx >= 1) return 0;
		}

		if (mCpu.HighSpeed)
		{
			int lx = mStatus.lx >> 1;
			if (ly == 153 && lx >= 6) return 0;
		}

		return (uint8)ly;
	}

	bool TriggerOAM()
	{
		if (mStatus.mode != 2) return false;
		int lx = mStatus.lx >> (mCpu.mStatus.speedDouble ? 1 : 2);
		return lx == (mStatus.ly == 0 ? 1 : 0);
	}

	// ---- io.cpp --------------------------------------------------------------------------------

	int VramAddress(uint32 address) => (mStatus.vramBank << 13) | (int)(address & 0x1fff);

	// readIO(cycle 2): returns `data` unchanged when the address is not handled here
	public uint8 ReadIO(uint32 address, uint8 data)
	{
		bool cgb = mGb.mCgb;
		if (address >= 0x8000 && address <= 0x9fff)
		{
			if (!CanAccessVRAM()) return data;
			return mVram[VramAddress(address)];
		}

		if (address >= 0xfe00 && address <= 0xfe9f)
		{
			if (!CanAccessOAM()) return data;
			return mOam[address & 0xff];
		}

		if (address < 0xff40 || address > 0xff7f) return data;

		switch (address)
		{
		case 0xff40: // LCDC
			return (uint8)((mStatus.bgEnable ? 1 : 0) | (mStatus.obEnable ? 2 : 0) | (mStatus.obSize ? 4 : 0)
				| (mStatus.bgTilemapSelect ? 8 : 0) | (mStatus.bgTiledataSelect ? 0x10 : 0)
				| (mStatus.windowDisplayEnable ? 0x20 : 0) | (mStatus.windowTilemapSelect ? 0x40 : 0)
				| (mStatus.displayEnable ? 0x80 : 0));
		case 0xff41: // STAT
			return (uint8)(((mHistory >> 8) & 3) | (CompareLYC() ? 4 : 0) | (mStatus.interruptHblank ? 8 : 0)
				| (mStatus.interruptVblank ? 0x10 : 0) | (mStatus.interruptOAM ? 0x20 : 0)
				| (mStatus.interruptLYC ? 0x40 : 0) | 0x80); // mode as of 4-cycles ago
		case 0xff42: return mStatus.scy;
		case 0xff43: return mStatus.scx;
		case 0xff44: return GetLY();
		case 0xff45: return mStatus.lyc;
		case 0xff46: return mStatus.dmaBank;
		case 0xff47: return (uint8)(mBgp[0] | mBgp[1] << 2 | mBgp[2] << 4 | mBgp[3] << 6);
		case 0xff48: return (uint8)(mObp[0] | mObp[1] << 2 | mObp[2] << 4 | mObp[3] << 6);
		case 0xff49: return (uint8)(mObp[4] | mObp[5] << 2 | mObp[6] << 4 | mObp[7] << 6);
		case 0xff4a: return mStatus.wy;
		case 0xff4b: return mStatus.wx;
		case 0xff4f: // VBK
			if (cgb && mCpu.mStatus.cgbMode) return (uint8)mStatus.vramBank;
		case 0xff68: // BGPI
			if (cgb) return (uint8)((data & 0x40) | mStatus.bgpi | (mStatus.bgpiIncrement ? 0x80 : 0));
		case 0xff69: // BGPD
			if (cgb && ((!mCpu.mStatus.cgbMode && mGb.mCart.mBootromEnable) || mCpu.mStatus.cgbMode))
				return (uint8)(mBgpd[mStatus.bgpi >> 1] >> ((mStatus.bgpi & 1) * 8));
		case 0xff6a: // OBPI
			if (cgb) return (uint8)((data & 0x40) | (mStatus.obpi & 0x3f) | (mStatus.obpiIncrement ? 0x80 : 0));
		case 0xff6b: // OBPD
			if (cgb && ((!mCpu.mStatus.cgbMode && mGb.mCart.mBootromEnable) || mCpu.mStatus.cgbMode))
				return (uint8)(mObpd[(mStatus.obpi >> 1) & 31] >> ((mStatus.obpi & 1) * 8));
		default: {}
		}

		return data;
	}

	// writeIO(cycle 2 or 4)
	public void WriteIO(uint32 cycle, uint32 address, uint8 data)
	{
		bool cgb = mGb.mCgb;
		if (address >= 0x8000 && address <= 0x9fff && cycle == 2)
		{
			mVram[VramAddress(address)] = data;
			return;
		}

		if (address >= 0xfe00 && address <= 0xfe9f && cycle == 2)
		{
			if (mStatus.dmaActive && mStatus.dmaClock >= 8) return;
			mOam[address & 0xff] = data;
			return;
		}

		if (address < 0xff40 || address > 0xff7f) return;

		if (address == 0xff40 && cycle == 4) // LCDC
		{
			bool enable = (data & 0x80) != 0;
			if (mStatus.displayEnable != enable)
			{
				mStatus.mode = 0;
				mStatus.ly = 0;
				mStatus.lx = 0;
				if (enable) mLatch.displayEnable = true;

				// restart cothread to begin new frame (the clock is kept)
				Restart();
			}

			mStatus.bgEnable = (data & 1) != 0;
			mStatus.obEnable = (data & 2) != 0;
			mStatus.obSize = (data & 4) != 0;
			mStatus.bgTilemapSelect = (data & 8) != 0;
			mStatus.bgTiledataSelect = (data & 0x10) != 0;
			mStatus.windowDisplayEnable = (data & 0x20) != 0;
			mStatus.windowTilemapSelect = (data & 0x40) != 0;
			mStatus.displayEnable = enable;
			return;
		}

		if (!cgb && address == 0xff41 && cycle == 2) // STAT
		{
			// hardware bug: writes to STAT on non-CGB hardware force-enable flags for 1 T-cycle.
			// this can generate spurious interrupts if the STAT line is currently low.
			mStatus.interruptHblank = true;
			mStatus.interruptVblank = true;
			mStatus.interruptOAM = true;
			mStatus.interruptLYC = true;
			return;
		}

		if (address == 0xff41 && cycle == 4) // STAT
		{
			mStatus.interruptHblank = (data & 8) != 0;
			mStatus.interruptVblank = (data & 0x10) != 0;
			mStatus.interruptOAM = (data & 0x20) != 0;
			mStatus.interruptLYC = (data & 0x40) != 0;
			return;
		}

		if (cycle != 2) return;

		switch (address)
		{
		case 0xff42: mStatus.scy = data;
		case 0xff43: mStatus.scx = data;
		case 0xff45: mStatus.lyc = data;
		case 0xff46: // DMA
			mStatus.dmaBank = data;
			mStatus.dmaActive = true;
			mStatus.dmaClock = 0;
		case 0xff47:
			mBgp[0] = (uint8)(data & 3); mBgp[1] = (uint8)((data >> 2) & 3);
			mBgp[2] = (uint8)((data >> 4) & 3); mBgp[3] = (uint8)((data >> 6) & 3);
		case 0xff48:
			mObp[0] = (uint8)(data & 3); mObp[1] = (uint8)((data >> 2) & 3);
			mObp[2] = (uint8)((data >> 4) & 3); mObp[3] = (uint8)((data >> 6) & 3);
		case 0xff49:
			mObp[4] = (uint8)(data & 3); mObp[5] = (uint8)((data >> 2) & 3);
			mObp[6] = (uint8)((data >> 4) & 3); mObp[7] = (uint8)((data >> 6) & 3);
		case 0xff4a: mStatus.wy = data;
		case 0xff4b: mStatus.wx = data;
		case 0xff4f: // VBK
			if (cgb && mCpu.mStatus.cgbMode) mStatus.vramBank = data & 1;
		case 0xff68: // BGPI
			if (cgb)
			{
				mStatus.bgpi = data & 0x3f;
				mStatus.bgpiIncrement = (data & 0x80) != 0;
			}
		case 0xff69: // BGPD
			if (cgb && ((!mCpu.mStatus.cgbMode && mGb.mCart.mBootromEnable) || mCpu.mStatus.cgbMode))
			{
				int idx = mStatus.bgpi >> 1;
				if ((mStatus.bgpi & 1) == 0) mBgpd[idx] = (uint16)((mBgpd[idx] & 0xff00) | data);
				else mBgpd[idx] = (uint16)((mBgpd[idx] & 0x00ff) | ((int)data << 8));
				if (mStatus.bgpiIncrement) mStatus.bgpi = (mStatus.bgpi + 1) & 0x3f;
			}
		case 0xff6a: // OBPI
			if (cgb)
			{
				mStatus.obpi = data;
				mStatus.obpiIncrement = (data & 0x80) != 0;
			}
		case 0xff6b: // OBPD
			if (cgb && ((!mCpu.mStatus.cgbMode && mGb.mCart.mBootromEnable) || mCpu.mStatus.cgbMode))
			{
				int idx = (mStatus.obpi >> 1) & 31;
				if ((mStatus.obpi & 1) == 0) mObpd[idx] = (uint16)((mObpd[idx] & 0xff00) | data);
				else mObpd[idx] = (uint16)((mObpd[idx] & 0x00ff) | ((int)data << 8));
				if (mStatus.obpiIncrement) mStatus.obpi = (mStatus.obpi + 1) & 0xff;
			}
		default: {}
		}
	}

	// ---- rendering (dmg.cpp / cgb.cpp) -----------------------------------------------------------

	void Run()
	{
		if (mGb.mCgb) RunCGB(); else RunDMG();
	}

	void Scanline()
	{
		if (mGb.mCgb) ScanlineCGB(); else ScanlineDMG();
	}

	void ReadTileDMG(bool select, int x, int y, ref int tiledata)
	{
		int tilemapAddress = 0x1800 + ((select ? 1 : 0) << 10);
		tilemapAddress += (((y >> 3) << 5) + (x >> 3)) & 0x03ff;
		tilemapAddress &= 0x1fff;

		int tile = mVram[tilemapAddress];

		int tiledataAddress;
		if (!mStatus.bgTiledataSelect)
			tiledataAddress = 0x1000 + ((int)(int8)tile << 4);
		else
			tiledataAddress = 0x0000 + (tile << 4);

		tiledataAddress = (tiledataAddress + ((y & 7) << 1)) & 0x1fff;

		tiledata = mVram[tiledataAddress] | ((int)mVram[(tiledataAddress + 1) & 0x3fff] << 8);
	}

	void ReadObjectDMG(int y, int tile, int attributes, ref int tiledata)
	{
		var y, tile;
		int Height = !mStatus.obSize ? 8 : 16;

		if (mStatus.obSize) tile &= ~1;
		y = (int)mStatus.ly - y;

		if ((attributes & 0x40) != 0) y ^= Height - 1;
		int tiledataAddress = ((tile << 4) + (y << 1)) & 0x1fff;
		tiledata = mVram[tiledataAddress] | ((int)mVram[(tiledataAddress + 1) & 0x3fff] << 8);
		if ((attributes & 0x20) != 0) tiledata = HFlip(tiledata);
	}

	void FindSprites()
	{
		mPx = 0;

		int Height = !mStatus.obSize ? 8 : 16;
		mSprites = 0;

		// find first ten sprites on this scanline
		for (int n = 0; n < 40 * 4; n += 4)
		{
			GbSprite* s = &mSprite[mSprites];
			s.y = (int)mOam[n + 0] - 16;
			s.x = (int)mOam[n + 1] - 8;
			s.tile = mOam[n + 2];
			s.attributes = mOam[n + 3];

			if ((int)mStatus.ly < s.y) continue;
			if ((int)mStatus.ly >= s.y + Height) continue;

			if (++mSprites == 10) break;
		}
	}

	// stable sort by X coordinate (std::stable_sort with l.x < r.x)
	void SortSprites()
	{
		for (int i = 1; i < mSprites; i++)
		{
			GbSprite key = mSprite[i];
			int j = i - 1;
			while (j >= 0 && key.x < mSprite[j].x)
			{
				mSprite[j + 1] = mSprite[j];
				j--;
			}
			mSprite[j + 1] = key;
		}
	}

	void ScanlineDMG()
	{
		FindSprites();
		SortSprites();
	}

	void RunDMG()
	{
		mBg = default;
		mOb = default;

		int color = 0;
		if (mStatus.bgEnable) RunBackgroundDMG();
		if (mLatch.windowDisplayEnable) RunWindowDMG();
		if (mStatus.obEnable) RunObjectsDMG();

		if (mOb.palette == 0)
		{
			color = mBg.color;
		}
		else if (mBg.palette == 0)
		{
			color = mOb.color;
		}
		else if (mOb.priority)
		{
			color = mOb.color;
		}
		else
		{
			color = mBg.color;
		}

		int p = mPx++;
		// LCD is still blank during the first frame
		if (!mLatch.displayEnable) mFrame[(int)mStatus.ly * 160 + p] = mDmgPalette[color & 3];
	}

	void RunBackgroundDMG()
	{
		int scrollY = (mStatus.ly + mStatus.scy) & 0xff;
		int scrollX = (mPx + mStatus.scx) & 0xff;
		int tileX = scrollX & 7;
		if (tileX == 0 || mPx == 0) ReadTileDMG(mStatus.bgTilemapSelect, scrollX, scrollY, ref mBackground.tiledata);

		int index = ((mBackground.tiledata >> (7 - tileX)) & 1) | (((mBackground.tiledata >> (15 - tileX)) & 1) << 1);

		mBg.color = mBgp[index];
		mBg.palette = index;
	}

	void RunWindowDMG()
	{
		if (mStatus.ly < mStatus.wy) return;
		if (mPx + 7 < mStatus.wx) return;
		if (mPx + 7 == mStatus.wx) mLatch.wy++;
		if (!mStatus.bgEnable) return;

		int scrollY = (mLatch.wy - 1) & 0xff;
		int scrollX = (mPx + 7 - mLatch.wx) & 0xff;
		int tileX = scrollX & 7;

		if (tileX == 0 || mPx == 0) ReadTileDMG(mStatus.windowTilemapSelect, scrollX, scrollY, ref mWindow.tiledata);

		int index = ((mWindow.tiledata >> (7 - tileX)) & 1) | (((mWindow.tiledata >> (15 - tileX)) & 1) << 1);

		mBg.color = mBgp[index];
		mBg.palette = index;
	}

	void RunObjectsDMG()
	{
		// render backwards, so that first sprite has priority
		for (int n = mSprites - 1; n >= 0; n--)
		{
			GbSprite* s = &mSprite[n];

			int tileX = mPx - s.x;
			if (tileX < 0 || tileX > 7) continue;
			if (tileX == 0 || mPx == 0) ReadObjectDMG(s.y, s.tile, s.attributes, ref s.tiledata);

			int index = ((s.tiledata >> (7 - tileX)) & 1) | (((s.tiledata >> (15 - tileX)) & 1) << 1);
			if (index == 0) continue;
			int palette = (((s.attributes >> 4) & 1) << 2) | index;

			mOb.color = mObp[palette];
			mOb.palette = index;
			mOb.priority = (s.attributes & 0x80) == 0;
		}
	}

	void ReadTileCGB(bool select, int x, int y, ref int tiledata, ref int attributes)
	{
		var y;
		if (!mCpu.mStatus.cgbMode) { ReadTileDMG(select, x, y, ref tiledata); return; }

		int tilemapAddress = 0x1800 + ((select ? 1 : 0) << 10);
		tilemapAddress += (((y >> 3) << 5) + (x >> 3)) & 0x03ff;
		tilemapAddress &= 0x3fff;

		int tile = mVram[0x0000 + tilemapAddress];
		attributes = mVram[(0x2000 + tilemapAddress) & 0x3fff];

		int tiledataAddress = (attributes & 8) != 0 ? 0x2000 : 0x0000;
		if (!mStatus.bgTiledataSelect)
			tiledataAddress += 0x1000 + ((int)(int8)tile << 4);
		else
			tiledataAddress += 0x0000 + (tile << 4);

		if ((attributes & 0x40) != 0) y ^= 7;
		tiledataAddress = (tiledataAddress + ((y & 7) << 1)) & 0x3fff;

		tiledata = mVram[tiledataAddress] | ((int)mVram[(tiledataAddress + 1) & 0x3fff] << 8);
		if ((attributes & 0x20) != 0) tiledata = HFlip(tiledata);
	}

	void ReadObjectCGB(int y, int tile, int attributes, ref int tiledata)
	{
		if (!mCpu.mStatus.cgbMode) { ReadObjectDMG(y, tile, attributes, ref tiledata); return; }

		var y, tile;
		int Height = !mStatus.obSize ? 8 : 16;
		if (mStatus.obSize) tile &= ~1;
		y = (int)mStatus.ly - y;

		if ((attributes & 0x40) != 0) y ^= Height - 1;
		int tiledataAddress = (((attributes & 8) != 0 ? 0x2000 : 0x0000) + (tile << 4) + (y << 1)) & 0x3fff;
		tiledata = mVram[tiledataAddress] | ((int)mVram[(tiledataAddress + 1) & 0x3fff] << 8);
		if ((attributes & 0x20) != 0) tiledata = HFlip(tiledata);
	}

	void ScanlineCGB()
	{
		FindSprites();
		// sort by X-coordinate if opri (DMG priority) is enabled
		if (mCpu.mStatus.opri) SortSprites();
	}

	void RunCGB()
	{
		mBg = default;
		mOb = default;

		int color = 0x7fff;
		bool cgbMode = mCpu.mStatus.cgbMode;
		if (cgbMode || mStatus.bgEnable) RunBackgroundCGB();
		if (mLatch.windowDisplayEnable) RunWindowCGB();
		if (mStatus.obEnable) RunObjectsCGB();

		if (cgbMode)
		{
			if (mOb.palette == 0)
			{
				color = mBg.color;
			}
			else if (mBg.palette == 0)
			{
				color = mOb.color;
			}
			else if (!mStatus.bgEnable)
			{
				color = mOb.color;
			}
			else if (mBg.priority)
			{
				color = mBg.color;
			}
			else if (mOb.priority)
			{
				color = mOb.color;
			}
			else
			{
				color = mBg.color;
			}
		}
		else
		{
			if (mOb.palette == 0)
			{
				color = mBg.color;
			}
			else if (mBg.palette == 0)
			{
				color = mOb.color;
			}
			else if (mOb.priority)
			{
				color = mOb.color;
			}
			else
			{
				color = mBg.color;
			}
		}

		int p = mPx++;
		mFrame[(int)mStatus.ly * 160 + p] = mCgbColors[color & 0x7fff];
	}

	void RunBackgroundCGB()
	{
		int scrollY = (mStatus.ly + mStatus.scy) & 0xff;
		int scrollX = (mPx + mStatus.scx) & 0xff;
		int tileX = scrollX & 7;
		if (tileX == 0 || mPx == 0) ReadTileCGB(mStatus.bgTilemapSelect, scrollX, scrollY, ref mBackground.tiledata, ref mBackground.attributes);

		int index = ((mBackground.tiledata >> (7 - tileX)) & 1) | (((mBackground.tiledata >> (15 - tileX)) & 1) << 1);
		int palette = ((mBackground.attributes & 7) << 2) | index;

		if (!mCpu.mStatus.cgbMode) palette = mBgp[index];
		mBg.color = mBgpd[palette & 31] & 0x7fff;
		mBg.palette = index;
		if (mCpu.mStatus.cgbMode) mBg.priority = (mBackground.attributes & 0x80) != 0;
	}

	void RunWindowCGB()
	{
		if (mStatus.ly < mStatus.wy) return;
		if (mPx + 7 < mStatus.wx) return;
		if (mPx + 7 == mStatus.wx) mLatch.wy++;
		if (!mCpu.mStatus.cgbMode && !mStatus.bgEnable) return;

		int scrollY = (mLatch.wy - 1) & 0xff;
		int scrollX = (mPx + 7 - mLatch.wx) & 0xff;
		int tileX = scrollX & 7;

		if (tileX == 0 || mPx == 0) ReadTileCGB(mStatus.windowTilemapSelect, scrollX, scrollY, ref mWindow.tiledata, ref mWindow.attributes);

		int index = ((mWindow.tiledata >> (7 - tileX)) & 1) | (((mWindow.tiledata >> (15 - tileX)) & 1) << 1);
		int palette = ((mWindow.attributes & 7) << 2) | index;

		if (!mCpu.mStatus.cgbMode) palette = mBgp[index];

		mBg.color = mBgpd[palette & 31] & 0x7fff;
		mBg.palette = index;
		if (mCpu.mStatus.cgbMode) mBg.priority = (mWindow.attributes & 0x80) != 0;
	}

	void RunObjectsCGB()
	{
		// render backwards, so that first sprite has priority
		for (int n = mSprites - 1; n >= 0; n--)
		{
			GbSprite* s = &mSprite[n];

			int tileX = mPx - s.x;
			if (tileX < 0 || tileX > 7) continue;
			if (tileX == 0 || mPx == 0) ReadObjectCGB(s.y, s.tile, s.attributes, ref s.tiledata);

			int index = ((s.tiledata >> (7 - tileX)) & 1) | (((s.tiledata >> (15 - tileX)) & 1) << 1);
			if (index == 0) continue;
			int palette = ((s.attributes & 7) << 2) | index;

			if (!mCpu.mStatus.cgbMode)
			{
				int pal1 = (s.attributes >> 4) & 1;
				palette = mObp[(pal1 << 2) | index] + (pal1 << 2);
			}

			mOb.color = mObpd[palette & 31] & 0x7fff;
			mOb.palette = index;
			mOb.priority = (s.attributes & 0x80) == 0;
		}
	}
}
