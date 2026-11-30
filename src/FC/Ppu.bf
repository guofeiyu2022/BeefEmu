// Ported from ares (ISC license), ares/fc/ppu/{ppu,memory,render,scroll,sprite,model}.cpp
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
//
// ares writes PPU::renderScanline() as a coroutine that calls step() once per dot clock. Here it is
// a per-dot state machine: Tick() == "one step() call plus whatever code ran just before it".
//
// Order inside Tick() mirrors the original exactly:
//   1. deferred "lx++" of the previous dot (and scanline()/prologue if the line ended)
//   2. the render/fetch code that sat before this dot's step() call
//   3. the body of PPU::step() (scroll, sprite evaluation, NMI edges ...)
//   4. advance the clock; lx is NOT incremented until the next Tick(), so the CPU always observes
//      lx of the dot that just completed (writeIO relies on `io.lx == 257`).
using System;

namespace BeefEmu.FC;

// n15 VRAM address register with named bit ranges (ares BitRange<15,lo,hi>)
class Reg15
{
	public uint16 mData;

	[Inline] public uint32 TileX => (uint32)mData & 31;
	[Inline] public uint32 TileY => ((uint32)mData >> 5) & 31;
	[Inline] public uint32 NametableX => ((uint32)mData >> 10) & 1;
	[Inline] public uint32 NametableY => ((uint32)mData >> 11) & 1;
	[Inline] public uint32 FineY => ((uint32)mData >> 12) & 7;
	[Inline] public uint32 Nametable => ((uint32)mData >> 10) & 3;
	[Inline] public uint32 Address => (uint32)mData & 0x7fff;
	[Inline] public uint32 AttrX => ((uint32)mData >> 2) & 7;
	[Inline] public uint32 AttrY => ((uint32)mData >> 7) & 7;

	void Set(int lo, uint32 widthMask, uint32 v)
	{
		uint32 m = widthMask << lo;
		mData = (uint16)((((uint32)mData & ~m) | ((v & widthMask) << lo)) & 0x7fff);
	}

	public void SetTileX(uint32 v) { Set(0, 31, v); }
	public void SetTileY(uint32 v) { Set(5, 31, v); }
	public void SetNametableX(uint32 v) { Set(10, 1, v); }
	public void SetNametableY(uint32 v) { Set(11, 1, v); }
	public void SetFineY(uint32 v) { Set(12, 7, v); }
	public void SetNametable(uint32 v) { Set(10, 3, v); }
	public void SetAddress(uint32 v) { mData = (uint16)(v & 0x7fff); }
	public void SetAddressLo(uint32 v) { Set(0, 0xff, v); }
	public void SetAddressHi(uint32 v) { Set(8, 0x7f, v); }
}

class SpriteLatch
{
	public uint8 mId = 64;
	public uint8 mY = 0xff;
	public uint8 mTile = 0xff;
	public uint8 mAttr = 0xff;
	public uint8 mX = 0xff;
	public uint8 mTiledataLo;
	public uint8 mTiledataHi;
	public bool mCounting;

	public void Reset()
	{
		mId = 64; mY = 0xff; mTile = 0xff; mAttr = 0xff; mX = 0xff;
		mTiledataLo = 0; mTiledataHi = 0; mCounting = false;
	}
}

class Ppu
{
	const uint32 OutWidth = 283;
	const uint32 OutMaxHeight = 288;

	Famicom mSys;

	public ByteMem mCiram = new .() ~ delete _;
	public ByteMem mOam = new .() ~ delete _;
	public ByteMem mSoam = new .() ~ delete _;
	public uint8[32] mCgram; // n6

	// ---- Model::Raster ---------------------------------------------------------------------
	uint32 mClockDivider;
	uint32 mScanlines;
	uint32 mVblankScanline;
	uint32 mCanvasHeight;
	uint32 mViewportX;
	uint32 mViewportY;
	uint32 mViewportWidth;
	uint32 mViewportHeight;
	uint32 mOutputOffset;
	uint32 mSpriteEvalStart;
	uint32 mSpriteEvalEnd;
	uint32 mVisibleTop;
	uint32 mVisibleLeft;
	uint32 mVisibleRight;
	bool mOddFrameCycleSkip;
	bool mFixedBackdrop;
	uint32 mBackdropColor;

	// ---- registers -------------------------------------------------------------------------
	Reg15 mScroll = new .() ~ delete _;
	bool mScrollLatch;
	uint32 mScrollFineX;
	uint8 mScrollTransferDelay;

	Reg15 mVar = new .() ~ delete _;
	uint8 mVarLatchData;
	uint8 mVarBlockingRead;

	// struct IO
	uint16 mBusAddress; // n14
	uint8 mMdr;
	uint32 mField;      // n1
	uint32 mLx;
	uint32 mLy;
	bool mNmiHold;
	bool mNmiFlag;
	bool mRenderingRead;
	uint32 mVramIncrement = 1;
	uint32 mSpriteAddress;
	uint32 mBgAddress;
	uint32 mSpriteHeight = 8;
	bool mMasterSelect;
	bool mNmiEnable;
	bool mGrayscale;
	bool mBgEdgeEnable;
	bool mSpriteEdgeEnable;
	bool mBgEnable;
	bool mSpriteEnable;
	uint32 mEmphasis;
	bool mSpriteZeroHit;

	// struct Latches
	uint32 mAttributeLo; // n16
	uint32 mAttributeHi;
	uint32 mTiledataLo;
	uint32 mTiledataHi;
	uint8[8] mOamId;
	SpriteLatch[8] mLatchOam;

	// struct SpriteEvaluation
	bool mSpriteOverflow;
	uint8 mOamAddress;
	uint8 mOamData;
	bool mOamMainCounterOverflow;
	uint8 mOamTempCounter; // n5
	bool mOamTempCounterOverflow;

	// ---- per-dot state machine -------------------------------------------------------------
	bool mAdvance;       // a dot completed and its lx++ is still pending
	bool mSkip;          // odd-frame cycle skip decided at dot 337
	uint32 mOutBase;     // row offset into mPixels
	uint32 mNametable;   // values carried between the dots of one 8-dot fetch group
	uint32 mTileAddr;
	uint32 mAttribute;
	uint32 mFetchLo;
	uint32 mFetchHi;
	uint32 mSprTileAddr;

	// ---- output ----------------------------------------------------------------------------
	uint16[] mPixels = new uint16[OutWidth * OutMaxHeight] ~ delete _;
	public uint32[] mFrame = new uint32[OutWidth * OutMaxHeight] ~ delete _;
	public uint32 mFrameWidth;
	public uint32 mFrameHeight;
	// Full 283 x canvasHeight picture, exactly what ares captures with its screenshot function.
	public uint32[] mCanvas = new uint32[OutWidth * OutMaxHeight] ~ delete _;
	public uint32 CanvasWidth => OutWidth;
	public uint32 CanvasHeight => mCanvasHeight;
	uint32[] mPalette = new uint32[512] ~ delete _;

	static readonly uint8[32] sCgramBootValue = .(
		0x09, 0x01, 0x00, 0x01, 0x00, 0x02, 0x02, 0x0D,
		0x08, 0x10, 0x08, 0x24, 0x00, 0x00, 0x04, 0x2C,
		0x09, 0x01, 0x34, 0x03, 0x00, 0x04, 0x00, 0x14,
		0x08, 0x3A, 0x00, 0x02, 0x00, 0x20, 0x2C, 0x08);

	public this(Famicom sys)
	{
		mSys = sys;
		for (int i < 8) mLatchOam[i] = new SpriteLatch();

		mCiram.Allocate(2048, 0);
		mOam.Allocate(256, 0);
		mSoam.Allocate(32, 0);
		LoadModel(sys.mRegion);
		BuildPalette();
	}

	public ~this()
	{
		for (int i < 8) delete mLatchOam[i];
	}

	// ---- model.cpp -------------------------------------------------------------------------

	void LoadModel(Region region)
	{
		switch (region)
		{
		case .NTSCJ, .NTSCU: // RP2C02
			SetRaster(4, 262, 241, 242, 16, 0, 256, 240, 16, 1, 0, 0, 0, 255, true, false, 0);
		case .PAL: // RP2C07
			SetRaster(5, 312, 241, 288, 18, 0, 256, 240, 18, 264, 310, 1, 2, 253, false, true, 0x3f);
		case .Dendy: // UA6538
			SetRaster(5, 312, 291, 242, 16, 0, 256, 240, 18, 1, 0, 0, 0, 255, false, false, 0);
		}
	}

	void SetRaster(uint32 div, uint32 lines, uint32 vblank, uint32 canvasH, uint32 vx, uint32 vy, uint32 vw, uint32 vh,
		uint32 outOffset, uint32 evalStart, uint32 evalEnd, uint32 visTop, uint32 visLeft, uint32 visRight,
		bool oddSkip, bool fixedBackdrop, uint32 backdropColor)
	{
		mClockDivider = div; mScanlines = lines; mVblankScanline = vblank; mCanvasHeight = canvasH;
		mViewportX = vx; mViewportY = vy; mViewportWidth = vw; mViewportHeight = vh;
		mOutputOffset = outOffset; mSpriteEvalStart = evalStart; mSpriteEvalEnd = evalEnd;
		mVisibleTop = visTop; mVisibleLeft = visLeft; mVisibleRight = visRight;
		mOddFrameCycleSkip = oddSkip; mFixedBackdrop = fixedBackdrop; mBackdropColor = backdropColor;
	}

	bool EvaluatesSprites(uint32 y) => y < 240 || (y >= mSpriteEvalStart && y <= mSpriteEvalEnd);
	bool RestrictsOAM(uint32 y) => EvaluatesSprites(y) || y == mScanlines - 1;
	bool PixelVisible(uint32 x, uint32 y) => y >= mVisibleTop && x >= mVisibleLeft && x <= mVisibleRight;
	uint32 Backdrop(uint32 color) => mFixedBackdrop ? mBackdropColor : color;

	static bool Wave(int32 phase, int32 color) => (color + phase + 8) % 12 < 6;

	// Model::color(): NTSC composite signal decode for a 9-bit (emphasis << 6 | palette) index.
	void BuildPalette()
	{
		const double saturation = 1.5;
		const double hue = 0.0;
		const double contrast = 1.0;
		const double brightness = 1.0;
		const double gamma = 2.2;
		const double black = 0.518;
		const double white = 1.962;
		const double attenuation = 0.746;
		double[8] levels = .(0.350, 0.518, 0.962, 1.550, 1.094, 1.506, 1.962, 1.962);

		for (int32 input < 512)
		{
			int32 color = input & 0x0f;
			int32 level = color < 0xe ? ((input >> 4) & 3) : 1;

			double[2] loAndHi = .(
				levels[level + 4 * (color == 0x0 ? 1 : 0)],
				levels[level + 4 * (color < 0xd ? 1 : 0)]);

			double y = 0.0, i = 0.0, q = 0.0;
			for (int32 phase < 12)
			{
				double spot = loAndHi[Wave(phase, color) ? 1 : 0];

				if (((input & 0x040) != 0 && Wave(phase, 12))
					|| ((input & 0x080) != 0 && Wave(phase, 4))
					|| ((input & 0x100) != 0 && Wave(phase, 8)))
					spot *= attenuation;

				double value = (spot - black) / (white - black);
				value = (value - 0.5) * contrast + 0.5;
				value *= brightness / 12.0;

				y += value;
				i += value * Math.Cos((Math.PI_d / 6.0) * (phase + hue));
				q += value * Math.Sin((Math.PI_d / 6.0) * (phase + hue));
			}

			i *= saturation;
			q *= saturation;

			uint32 red = ToByte(y + 0.946882 * i + 0.623557 * q, gamma);
			uint32 green = ToByte(y + -0.274788 * i + -0.635691 * q, gamma);
			uint32 blue = ToByte(y + -1.108545 * i + 1.709007 * q, gamma);
			mPalette[input] = 0xff000000 | (red << 16) | (green << 8) | blue;
		}
	}

	static uint32 ToByte(double v, double gamma)
	{
		double adjusted = v < 0.0 ? 0.0 : Math.Pow(v, 2.2 / gamma);
		double scaled = 65535.0 * adjusted;
		if (scaled < 0) scaled = 0;
		if (scaled > 65535.0) scaled = 65535.0;
		return ((uint32)scaled) >> 8; // 16-bit channel -> 8-bit
	}

	// ---- ppu.cpp ---------------------------------------------------------------------------

	public void Power(bool reset)
	{
		if (!reset)
		{
			mCiram.Fill(0);
			mOam.Fill(0);
			mSoam.Fill(0);
			for (int i < 32) mCgram[i] = sCgramBootValue[i];
		}

		mScroll.mData = 0;
		mScrollLatch = false;
		mScrollFineX = 0;
		mScrollTransferDelay = 0;

		mVar.mData = 0;
		mVarLatchData = 0;
		mVarBlockingRead = 0;

		mBusAddress = 0;
		mMdr = 0;
		mField = 0;
		mLx = 0;
		mLy = 0;
		mNmiHold = false;
		mNmiFlag = false;
		mRenderingRead = false;
		mVramIncrement = 1;
		mSpriteAddress = 0;
		mBgAddress = 0;
		mSpriteHeight = 8;
		mMasterSelect = false;
		mNmiEnable = false;
		mGrayscale = false;
		mBgEdgeEnable = false;
		mSpriteEdgeEnable = false;
		mBgEnable = false;
		mSpriteEnable = false;
		mEmphasis = 0;
		mSpriteZeroHit = false;

		mAttributeLo = 0; mAttributeHi = 0; mTiledataLo = 0; mTiledataHi = 0;
		for (int i < 8) { mOamId[i] = 0; mLatchOam[i].Reset(); }

		mSpriteOverflow = false;
		mOamAddress = 0;
		mOamData = 0;
		mOamMainCounterOverflow = false;
		mOamTempCounter = 0;
		mOamTempCounterOverflow = false;

		mAdvance = false;
		mSkip = false;
		LinePrologue();
	}

	// Start of PPU::renderScanline(): pick the output row and fill it with the backdrop colour.
	void LinePrologue()
	{
		if (mLy < mCanvasHeight)
		{
			mOutBase = mLy * OutWidth;
			uint32 backdrop = Backdrop((mEmphasis << 6) | ReadCGRAM(0));
			for (uint32 n < OutWidth) mPixels[mOutBase + n] = (uint16)backdrop;
		}
	}

	// PPU::scanline()
	void Scanline()
	{
		mLx = 0;
		mSkip = false;
		mLy++;
		if (mLy == mScanlines)
		{
			mLy = 0;
			Frame();
			mMdr = 0; // io.mdr decays after approx 1 frame
		}
		mSys.mCart.Scanline(mLy);
	}

	// PPU::frame(): publish the finished picture. The host loop returns at the next instruction
	// boundary, by which time the PPU may already have started row 0 of the next frame, so the
	// image is converted to ARGB right here instead of being read back later.
	void Frame()
	{
		mField ^= 1;

		mFrameWidth = mViewportWidth;
		mFrameHeight = mViewportHeight;
		for (uint32 y < mViewportHeight)
		{
			uint32 src = (y + mViewportY) * OutWidth + mViewportX;
			uint32 dst = y * mViewportWidth;
			for (uint32 x < mViewportWidth)
				mFrame[dst + x] = mPalette[mPixels[src + x] & 0x1ff];
		}
		for (uint32 i < OutWidth * mCanvasHeight)
			mCanvas[i] = mPalette[mPixels[i] & 0x1ff];
		mSys.mFrameReady = true;
	}

	public void Tick()
	{
		if (mAdvance)
		{
			mLx++;
			if (mLx == (mSkip ? 340U : 341U))
			{
				Scanline();
				LinePrologue();
			}
		}

		RenderPart();
		StepBody();

		mSys.mClkPpu += mClockDivider;
		mAdvance = true;
	}

	// The body of PPU::step() for one dot.
	void StepBody()
	{
		uint32 L = mScanlines;

		if (mVarBlockingRead != 0) mVarBlockingRead--;
		ScrollTransferDelay();

		if (Enable() && mLy == L - 1)
			CyclePrepareSpriteEvaluation();

		if (Enable() && EvaluatesSprites(mLy))
			CycleSpriteEvaluation();

		if (Enable() && (mLy < 240 || mLy == L - 1))
			CycleScroll();

		uint32 vbs = mVblankScanline;
		if (mLy == vbs - 1 && mLx == 1) { mBusAddress = (uint16)(mVar.Address & 0x3fff); mSys.mCart.PpuAddressBus(mBusAddress); }
		if (mLy == vbs - 1 && mLx == 340) mNmiHold = true;
		if (mLy == vbs && mLx == 0) mNmiFlag = mNmiHold;
		if (mLy == vbs && mLx == 2) mSys.mCpu.NmiLine(mNmiEnable && mNmiFlag);

		if (mLy == L - 2 && mLx == 340) { mSpriteZeroHit = false; mSpriteOverflow = false; }

		if (mLy == L - 2 && mLx == 340) mNmiHold = false;
		if (mLy == L - 1 && mLx == 0) mNmiFlag = mNmiHold;
		if (mLy == L - 1 && mLx == 2) mSys.mCpu.NmiLine(mNmiEnable && mNmiFlag);
	}

	// ---- memory.cpp ------------------------------------------------------------------------

	public uint8 ReadCIRAM(uint32 address) => mCiram.Read(address & 0x7ff);
	public void WriteCIRAM(uint32 address, uint8 data) { mCiram.Write(address & 0x7ff, data); }

	uint8 ReadCGRAM(uint32 address)
	{
		var address;
		address &= 0x1f;
		if ((address & 0x3) == 0x0) address &= ~0x10U;
		uint8 data = mCgram[address];
		if (mGrayscale) data &= 0x30;
		return (uint8)(data & 0x3f);
	}

	void WriteCGRAM(uint32 addressIn, uint8 data)
	{
		uint32 address = addressIn & 0x1f;
		mCgram[address] = (uint8)(data & 0x3f);

		if ((address & 0x3) == 0x0)
			mCgram[address ^ 0x10] = (uint8)(data & 0x3f);
	}

	public uint8 ReadIO(uint16 address)
	{
		uint8 result = mMdr;

		switch (address & 7)
		{
		//PPUSTATUS
		case 2:
			result = (uint8)((result & ~0x20) | (mSpriteOverflow ? 0x20 : 0));
			result = (uint8)((result & ~0x40) | (mSpriteZeroHit ? 0x40 : 0));
			result = (uint8)((result & ~0x80) | (mNmiFlag ? 0x80 : 0));
			mScrollLatch = false;
			mNmiHold = false;
			mNmiFlag = false;
			mSys.mCpu.NmiLine(false);

		//OAMDATA
		case 4:
			result = mOam.Read(mOamAddress);

			if (RestrictsOAM(mLy))
				if (Enable())
					result = mOamData;

		//PPUDATA
		case 7:
			if (mVarBlockingRead != 0)
			{
				result = mMdr;
				break;
			}

			uint32 addr = mBusAddress;
			result = mVarLatchData;
			mRenderingRead = false;
			mVarLatchData = mSys.mCart.ReadChr(addr);
			mRenderingRead = true;
			if (addr >= 0x3f00)
				result = (uint8)(ReadCGRAM(addr) | (mMdr & 0xc0));

			if (Rendering())
			{
				IncrementVRAMAddressX();
				IncrementVRAMAddressY();
			}
			else
			{
				mVar.SetAddress(mVar.Address + mVramIncrement);
				mBusAddress = (uint16)(mVar.Address & 0x3fff);
				mSys.mCart.PpuAddressBus(mBusAddress);
			}

			mVarBlockingRead = 6;
		}

		mMdr = result;
		return result;
	}

	public void WriteIO(uint16 address, uint8 data)
	{
		mMdr = data;

		switch (address & 7)
		{
		//PPUCTRL
		case 0:
			mScroll.SetNametable((uint32)(data & 3));
			if (mLx == 257 && Rendering())
				mVar.SetNametableX((uint32)(mSys.mCpu.mOpenBus & 1));

			mVramIncrement = (data & 0x04) != 0 ? 32U : 1U;
			mSpriteAddress = (data & 0x08) != 0 ? 0x1000U : 0x0000U;
			mBgAddress = (data & 0x10) != 0 ? 0x1000U : 0x0000U;
			mSpriteHeight = (data & 0x20) != 0 ? 16U : 8U;
			mMasterSelect = (data & 0x40) != 0;
			mNmiEnable = (data & 0x80) != 0;
			mSys.mCpu.NmiLine(mNmiEnable && mNmiHold && mNmiFlag);

		//PPUMASK
		case 1:
			mGrayscale = (data & 0x01) != 0;
			mBgEdgeEnable = (data & 0x02) != 0;
			mSpriteEdgeEnable = (data & 0x04) != 0;
			mBgEnable = (data & 0x08) != 0;
			mSpriteEnable = (data & 0x10) != 0;
			mEmphasis = (uint32)(data >> 5);

		//PPUSTATUS
		case 2:
			break;

		//OAMADDR
		case 3:
			mOamAddress = data;

		//OAMDATA
		case 4:
			{
				uint8 oamValue = data;
				// Writes to OAMDATA during rendering do not modify OAM, but do perform a glitchy
				// increment of OAMADDR, bumping only the high 6 bits
				if (RestrictsOAM(mLy))
				{
					if (Enable())
					{
						OamMainIndexInc();
						mOamAddress = (uint8)(mOamAddress & ~3);
						return;
					}
				}

				// The three unimplemented bits of each sprite's byte 2 always read back as 0
				if ((mOamAddress & 3) == 2)
					oamValue = (uint8)(oamValue & ~0x1c);

				mOam.Write(mOamAddress, oamValue);
				mOamAddress++;
			}

		//PPUSCROLL
		case 5:
			if (!mScrollLatch)
			{
				mScrollFineX = (uint32)(data & 7);
				mScroll.SetTileX((uint32)(data >> 3));

				if (mLx == 257 && Rendering())
					mVar.SetTileX((uint32)(mSys.mCpu.mOpenBus >> 3));
			}
			else
			{
				mScroll.SetFineY((uint32)(data & 7));
				mScroll.SetTileY((uint32)(data >> 3));
			}
			mScrollLatch = !mScrollLatch;

		//PPUADDR
		case 6:
			if (!mScrollLatch)
			{
				mScroll.SetAddressHi((uint32)(data & 0x3f));
				if (mLx == 257 && Rendering())
					mVar.SetNametable((uint32)((mSys.mCpu.mOpenBus >> 2) & 3));
			}
			else
			{
				mScroll.SetAddressLo(data);
				mScrollTransferDelay = 3;
			}
			mScrollLatch = !mScrollLatch;

		//PPUDATA
		case 7:
			{
				uint32 addr = mBusAddress;
				if (addr >= 0x3f00)
					WriteCGRAM(addr, data);
				else
					mSys.mCart.WriteChr(addr, data);

				if (Rendering())
				{
					IncrementVRAMAddressX();
					IncrementVRAMAddressY();
				}
				else
				{
					mVar.SetAddress(mVar.Address + mVramIncrement);
					mBusAddress = (uint16)(mVar.Address & 0x3fff);
					mSys.mCart.PpuAddressBus(mBusAddress);
				}
			}
		}
	}

	// ---- render.cpp ------------------------------------------------------------------------

	bool Enable() => mBgEnable || mSpriteEnable;
	bool Rendering() => Enable() && (mLy < 240 || mLy == mScanlines - 1);

	uint32 LoadCHR(uint32 address)
	{
		if (Enable())
		{
			mBusAddress = (uint16)(address & 0x3fff);
			mSys.mCart.PpuAddressBus((uint16)address);
			return mSys.mCart.ReadChr(address);
		}
		return 0x00;
	}

	uint32 BgShift()
	{
		if (!Enable()) return 0;

		uint32 mask = 0x8000U >> mScrollFineX;
		uint32 palette = 0;

		palette |= (mTiledataLo & mask) != 0 ? 1U : 0U;
		palette |= (mTiledataHi & mask) != 0 ? 2U : 0U;
		palette |= (mAttributeLo & mask) != 0 ? 4U : 0U;
		palette |= (mAttributeHi & mask) != 0 ? 8U : 0U;
		mTiledataLo = (mTiledataLo << 1) & 0xffff;
		mTiledataHi = (mTiledataHi << 1) & 0xffff;
		mTiledataHi |= 0x0001;
		mAttributeLo = (mAttributeLo << 1) & 0xffff;
		mAttributeHi = (mAttributeHi << 1) & 0xffff;

		return palette;
	}

	void RenderPixel()
	{
		if (mLy >= mCanvasHeight) return;

		uint32 x = mLx - 1;
		uint32 objectPalette = 0;
		bool objectPriority = false;

		uint32 palette = BgShift();
		if ((palette & 3) == 0) palette = 0;
		if (!mBgEnable) palette = 0;
		if (!mBgEdgeEnable && x < 8) palette = 0;

		if (!PixelVisible(x, mLy)) return;

		for (int32 sprite = 7; sprite >= 0; sprite--)
		{
			let s = mLatchOam[sprite];
			if (s.mId == 64) continue;
			if (s.mX == 0) s.mCounting = false;
			if (s.mCounting)
			{
				s.mX--;
				continue;
			}
			if (!Enable()) continue;

			//shift out sprite pixels once x-position countdown expires
			uint32 spritePalette = 0;
			spritePalette |= (s.mTiledataLo & 0x80) != 0 ? 1U : 0U;
			spritePalette |= (s.mTiledataHi & 0x80) != 0 ? 2U : 0U;
			s.mTiledataLo <<= 1;
			s.mTiledataHi <<= 1;

			if (!mSpriteEnable) continue;
			if (!mSpriteEdgeEnable && x < 8) continue;
			if (spritePalette == 0) continue;

			if (s.mId == 0 && palette != 0 && x != 255) mSpriteZeroHit = true;
			spritePalette |= (uint32)(s.mAttr & 3) << 2;
			objectPriority = (s.mAttr & 0x20) != 0;
			objectPalette = 16 + spritePalette;
		}

		if (objectPalette != 0 && (palette == 0 || !objectPriority)) palette = objectPalette;

		uint32 color = 0;
		if (Enable() || (mVar.Address & 0x3fff) < 0x3f00)
			color = (mEmphasis << 6) | ReadCGRAM(palette);
		else
			color = (mEmphasis << 6) | ReadCGRAM(mVar.Address & 0x1f);

		mPixels[mOutBase + ((x + mOutputOffset) % OutWidth)] = (uint16)color;
	}

	static uint8 ReverseBits(uint8 v)
	{
		uint8 r = 0;
		for (int i < 8)
			if ((v & (1 << i)) != 0) r |= (uint8)(0x80 >> i);
		return r;
	}

	// Latch the background shifters from the last completed 8-dot fetch group.
	void ReloadTileLatches()
	{
		mAttributeLo = (mAttributeLo & 0xff00) | ((mAttribute & 1) != 0 ? 0xffU : 0x00U);
		mAttributeHi = (mAttributeHi & 0xff00) | ((mAttribute & 2) != 0 ? 0xffU : 0x00U);
		mTiledataLo = (mTiledataLo & 0xff00) | (mFetchLo & 0xff);
		mTiledataHi = (mTiledataHi & 0xff00) | (mFetchHi & 0xff);
	}

	uint32 AttributeBits(uint32 raw)
	{
		var raw;
		if ((mVar.TileY & 2) != 0) raw >>= 4;
		if ((mVar.TileX & 2) != 0) raw >>= 2;
		return raw;
	}

	// All render code of PPU::renderScanline() that ran between two step() calls, indexed by dot.
	void RenderPart()
	{
		uint32 L = mScanlines;
		uint32 lx = mLx;

		//Vblank: only step() runs
		if (mLy >= 240 && mLy <= L - 2) return;

		if (lx == 0) return;

		//  1-256
		if (lx <= 256)
		{
			if (lx == 1)
			{
				//force clear sprite counter at start of each scanline
				for (int i < 8) mOamId[i] = 64;
			}
			if (lx >= 9 && ((lx - 1) & 7) == 0) ReloadTileLatches();

			switch ((lx - 1) & 7)
			{
			case 0:
				mNametable = LoadCHR(0x2000 | (mVar.Address & 0xfff));
				mTileAddr = mBgAddress | (mNametable << 4) | mVar.FineY;
			case 2:
				mAttribute = LoadCHR(0x23c0 | (mVar.Nametable << 10) | (mVar.AttrY << 3) | mVar.AttrX);
				mAttribute = AttributeBits(mAttribute);
			case 4:
				mFetchLo = LoadCHR(mTileAddr + 0);
			case 6:
				mFetchHi = LoadCHR(mTileAddr + 8);
			default:
			}
			RenderPixel();
			return;
		}

		//257-320
		if (lx <= 320)
		{
			if (lx == 257)
			{
				ReloadTileLatches();
				for (uint32 n < 8)
				{
					let s = mLatchOam[n];
					s.mId = mOamId[n];
					s.mY = mSoam.Read(4 * n + 0);
					s.mTile = mSoam.Read(4 * n + 1);
					s.mAttr = mSoam.Read(4 * n + 2);
					s.mX = mSoam.Read(4 * n + 3);
				}
			}

			uint32 sprite = (lx - 257) >> 3;
			let s = mLatchOam[sprite];
			switch ((lx - 257) & 7)
			{
			case 0:
				mNametable = LoadCHR(0x2000 | (mVar.Address & 0xfff));
			case 2:
				LoadCHR(0x23c0 | (mVar.Nametable << 10) | ((mVar.TileY >> 2) << 3) | (mVar.TileX >> 2));
				mSprTileAddr = mSpriteHeight == 8
					? mSpriteAddress + (uint32)s.mTile * 16
					: ((uint32)(s.mTile & ~1) * 16 + (uint32)(s.mTile & 1) * 0x1000);
			case 4:
				{
					uint32 spriteY = (uint32)((int32)mLy - (int32)s.mY) & (mSpriteHeight - 1);
					if ((s.mAttr & 0x80) != 0) spriteY ^= mSpriteHeight - 1;
					mSprTileAddr += spriteY + (spriteY & 8);

					s.mTiledataLo = (uint8)LoadCHR(mSprTileAddr + 0);
					if ((s.mAttr & 0x40) != 0) s.mTiledataLo = ReverseBits(s.mTiledataLo);
				}
			case 6:
				s.mTiledataHi = (uint8)LoadCHR(mSprTileAddr + 8);
				if ((s.mAttr & 0x40) != 0) s.mTiledataHi = ReverseBits(s.mTiledataHi);
			default:
			}
			return;
		}

		//321-336
		if (lx <= 336)
		{
			if (lx == 329) ReloadTileLatches();

			switch ((lx - 321) & 7)
			{
			case 0:
				mNametable = LoadCHR(0x2000 | (mVar.Address & 0xfff));
				mTileAddr = mBgAddress | (mNametable << 4) | mVar.FineY;
			case 2:
				mAttribute = LoadCHR(0x23c0 | (mVar.Nametable << 10) | ((mVar.TileY >> 2) << 3) | (mVar.TileX >> 2));
				mAttribute = AttributeBits(mAttribute);
			case 4:
				mFetchLo = LoadCHR(mTileAddr + 0);
			case 6:
				mFetchHi = LoadCHR(mTileAddr + 8);
			default:
			}
			BgShift();
			return;
		}

		//337-338
		if (lx == 337)
		{
			ReloadTileLatches();
			LoadCHR(0x2000 | (mVar.Address & 0xfff));
			mSkip = mOddFrameCycleSkip && Enable() && mField == 1 && mLy == L - 1;
			return;
		}
		if (lx == 338) return;

		//339
		if (lx == 339)
		{
			LoadCHR(0x2000 | (mVar.Address & 0xfff));
			if (Enable())
			{
				for (int sprite < 8) mLatchOam[sprite].mCounting = true;
			}
			return;
		}

		//340: nothing (skipped entirely on odd frames)
	}

	// ---- scroll.cpp ------------------------------------------------------------------------

	void IncrementVRAMAddressX()
	{
		uint32 t = (mVar.TileX + 1) & 31;
		mVar.SetTileX(t);
		if (t == 0)
			mVar.SetNametableX(mVar.NametableX ^ 1);
	}

	void IncrementVRAMAddressY()
	{
		uint32 f = (mVar.FineY + 1) & 7;
		mVar.SetFineY(f);
		if (f == 0)
		{
			uint32 ty = (mVar.TileY + 1) & 31;
			mVar.SetTileY(ty);
			if (ty == 30)
			{
				mVar.SetNametableY(mVar.NametableY ^ 1);
				mVar.SetTileY(0);
			}
		}
	}

	void TransferScrollX()
	{
		mVar.SetTileX(mScroll.TileX);
		mVar.SetNametableX(mScroll.NametableX);
	}

	void TransferScrollY()
	{
		mVar.SetTileY(mScroll.TileY);
		mVar.SetNametableY(mScroll.NametableY);
		mVar.SetFineY(mScroll.FineY);
	}

	void CycleScroll()
	{
		if (mLx == 0) return;

		if (mLx <= 256)
		{
			if ((mLx & 7) != 0) return;

			IncrementVRAMAddressX();
			if (mLx == 256) IncrementVRAMAddressY();
			return;
		}

		if (mLx == 257)
		{
			TransferScrollX();
			return;
		}

		if (mLy == mScanlines - 1)
		{
			if (mLx >= 280 && mLx <= 304)
			{
				TransferScrollY();
				return;
			}
		}

		if (mLx > 320 && mLx <= 336)
		{
			if ((mLx & 7) != 0) return;

			IncrementVRAMAddressX();
			return;
		}
	}

	void ScrollTransferDelay()
	{
		if (mScrollTransferDelay == 0) return;
		mScrollTransferDelay--;
		if (mScrollTransferDelay != 0) return;

		bool isRendering = Rendering();
		bool isTransferX = isRendering && mLx != 0 && (mLx & 7) == 0 && (mLx <= 256 || mLx > 320);
		bool isTransferY = isRendering && mLx == 256;

		if (isTransferX)
		{
			mScroll.SetTileX(mVar.TileX & mScroll.TileX);
			mScroll.SetNametableX(mVar.NametableX & mScroll.NametableX);
		}

		if (isTransferY)
		{
			mScroll.SetTileY(mVar.TileY & mScroll.TileY);
			mScroll.SetNametableY(mVar.NametableY & mScroll.NametableY);
			mScroll.SetFineY(mVar.FineY & mScroll.FineY);
		}

		TransferScrollX();
		TransferScrollY();

		if (!isRendering)
		{
			mBusAddress = (uint16)(mVar.Address & 0x3fff);
			mSys.mCart.PpuAddressBus(mBusAddress);
		}
	}

	// ---- sprite.cpp ------------------------------------------------------------------------
	// oamMainCounter is oamAddress itself; its Timing is bits 0-1 and Index bits 2-7 (no carry
	// between the two sub-fields, as with ares BitRange).

	void OamMainIndexInc() { mOamAddress = (uint8)((mOamAddress & 3) | (((mOamAddress >> 2) + 1) << 2)); }
	void OamMainTimingInc() { mOamAddress = (uint8)((mOamAddress & ~3) | ((mOamAddress + 1) & 3)); }

	void CycleSpriteEvaluation()
	{
		uint32 lx = mLx;
		if (lx == 0) return;

		if (lx <= 64)
		{
			if ((lx & 1) == 1)
			{
				mOamData = 0xff;
			}
			else
			{
				mSoam.Write(mOamTempCounter, mOamData);
				mOamTempCounter = (uint8)((mOamTempCounter + 1) & 31);
			}
			if (lx == 64) mOamTempCounter = 0;
			return;
		}

		if (lx <= 256)
		{
			if ((lx & 1) == 1)
			{
				mOamData = mOam.Read(mOamAddress);
				return;
			}

			if (mOamMainCounterOverflow)
			{
				OamMainIndexInc();
				if (mOamTempCounterOverflow) mOamData = mSoam.Read(mOamTempCounter);
				return;
			}

			int32 ly = mLy == mScanlines - 1 ? -1 : (int32)mLy;
			uint32 y = (uint32)(ly - (int32)mOamData);

			if (mOamTempCounterOverflow)
				mOamData = mSoam.Read(mOamTempCounter);
			else
				mSoam.Write(mOamTempCounter, mOamData);

			if ((mOamTempCounter & 3) == 0)
			{
				if (mOamTempCounterOverflow)
				{
					if (y >= mSpriteHeight)
					{
						OamMainIndexInc();
						if ((mOamAddress >> 2) == 0) mOamMainCounterOverflow = true;
						OamMainTimingInc();
						return;
					}

					mSpriteOverflow = true;
				}
				else
				{
					if (y >= mSpriteHeight)
					{
						mOamAddress = (uint8)(mOamAddress & ~3);
						OamMainIndexInc();
						if ((mOamAddress >> 2) == 0) mOamMainCounterOverflow = true;
						return;
					}

					// first sprite evaluated should be treated as sprite zero
					mOamId[mOamTempCounter >> 2] = (lx == 66) ? 0 : 1;
				}
				mOamTempCounter = (uint8)((mOamTempCounter + 1) & 31);
				mOamAddress++;
				if (mOamAddress == 0) mOamMainCounterOverflow = true;
			}
			else
			{
				mOamTempCounter = (uint8)((mOamTempCounter + 1) & 31);
				mOamAddress++;
				if (mOamAddress == 0) mOamMainCounterOverflow = true;
				if (mOamTempCounter == 0) mOamTempCounterOverflow = true;
				if ((mOamTempCounter & 3) == 0 && y >= mSpriteHeight) mOamAddress = (uint8)(mOamAddress & ~3);
			}
			return;
		}

		if (lx <= 320)
		{
			uint32 d = lx - 257U;
			uint32 index = ((d >> 3) << 2) + Math.Min(d & 7, 3U);

			mOamAddress = 0;
			mOamTempCounter = 0;
			mOamMainCounterOverflow = false;
			mOamTempCounterOverflow = false;
			mOamData = mSoam.Read(index);
			return;
		}

		if (lx <= 340)
		{
			mOamData = mSoam.Read(0);
			return;
		}
	}

	void CyclePrepareSpriteEvaluation()
	{
		// Sprite evaluation does not happen on the pre-render scanline, so no sprites render on the
		// first scanline; this is why a sprite's Y coordinate has a one line offset.
		if (mLx > 0 && mLx <= 8)
		{
			if ((mOamAddress >> 2) >= 2)
			{
				mOam.Write(mLx - 1, mOam.Read((uint32)(mOamAddress & 0xf8) + mLx - 1));
			}
		}
	}
}
