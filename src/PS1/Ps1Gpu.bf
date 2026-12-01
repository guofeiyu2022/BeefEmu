// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
// Port of ares/ps1/gpu (gpu.cpp, io.cpp, gp0.cpp, gp1.cpp, scanout.cpp): GPU command FIFO, GP0/GP1 registers,
// display timing and scanout. Rendering lives in Ps1GpuRender.bf.
using System;

namespace BeefEmu.PS1;

struct TextureCacheEntry
{
	public uint32 tag;
	public uint16[4] data;
}

class Gpu : MemDevice, IThreadMain
{
	enum Mode : uint8 { Normal, CopyToVRAM, CopyFromVRAM }

	public const int OutputPitch = 2812 / 4; // Scanout::OutputPitch
	public const int OutputHeight = 576;
	const uint32 ClockScale = 4;
	const uint32 LineScale = 2;

	Ps1 mSys;
	public Thread mThread;
	public RamBlock mVram = new .() ~ delete _;
	public uint16*[512] mVram2D;
	public GpuRender mRender;

	public bool PixelAccuracy => mPixelAccuracy;
	bool mPixelAccuracy = false;

	// cached/renderer state
	public TextureCacheEntry[256] mTextureCache;
	public uint16[256] mClutCache;
	public uint32 mClutCacheTag4, mClutCacheTag8;
	public uint32 mTextureCycles, mTextureBlendPixels;
	bool mPendingTextureTiming;
	uint32 mTextureCyclesAtQueue, mTextureBlendPixelsAtQueue;
	public uint8[] mDitherTable = new uint8[4 * 4 * 256] ~ delete _;
	static GColor[] sColorTable ~ delete _;

	// display
	public uint32 mDisplayDotclock, mDisplayWidth, mDisplayHeight;
	bool mDisplayInterlace;
	bool mRefreshed;

	// io
	Mode mMode;
	uint32[3] mDividerPipeline = .(10, 10, 10);
	uint32 mDividerClocks;
	bool mField, mDisplayField;
	uint32 mHcounter, mVcounter; // n16
	uint32 mHtotalRemainder;
	int32 mPcounter, mDotcounter, mTimerDotcounter;
	uint32 mHblankClock;
	bool mHblankFired;
	uint32 mCopyX, mCopyY, mCopyW, mCopyH, mCopyPx, mCopyPy;

	uint32 mTexturePageBaseX; bool mTexturePageBaseY; uint32 mSemiTransparency, mTextureDepth;
	bool mDithering, mDrawToDisplay, mTexturePageBaseY2, mTexturePageBaseY2Enable, mTextureFlipX, mTextureFlipY;
	uint32 mTexWinMaskX, mTexWinMaskY, mTexWinOffsetX, mTexWinOffsetY;
	uint32 mAreaX1, mAreaY1, mAreaX2, mAreaY2;
	int32 mOffsetX, mOffsetY; // n11 sign handled on use
	uint32 mOffsetXRaw, mOffsetYRaw;
	public bool mForceMaskBit, mCheckMaskBit, mInterrupt, mDisplayDisable = true;
	uint32 mDmaDirection;
	public uint32 mDisplayStartX, mDisplayStartY;
	public uint32 mRangeX1 = 512, mRangeX2 = 512 + 256 * 10, mRangeY1 = 16, mRangeY2 = 16 + 240;
	public uint32 mHorizontalResolution; public bool mVerticalResolution, mVideoMode, mColorDepth, mInterlace, mReverseFlag;
	uint32 mDataReadBuffer, mVramReadWord;
	bool mVramReadWordValid, mVramReadLatchValid;
	uint32[64] mReadTransferFifo;
	uint32 mReadTransferFifoLength;
	uint32 mTexturePaletteX, mTexturePaletteY;
	bool mPolylineActive;

	// fill
	bool mFillActive, mFillRestricted;
	uint32 mFillParity, mFillX, mFillY, mFillWidth, mFillHeight, mFillColor, mFillClocks, mFillElapsed, mFillWritten;

	// command fifo
	const uint32 FifoDepth = 16;
	const uint32 FifoPtrMask = 31;
	uint32[16] mFifoBuffer;
	uint32 mFifoWrite, mFifoRead;

	uint32 mIngressLength, mIngressTarget;

	uint32[256] mLatchData;
	uint32 mLatchLength, mLatchTarget;
	bool mLatchReady;

	// GP0 queue
	uint32 mQCommand, mQLength, mQCounterX;
	uint32[256] mQData;

	uint8[256] mCmdInfo;

	// scanout
	uint32 sDepth, sDotclock, sRangeY1, sRangeY2;
	bool sInterlace, sInterleaved, sPal, sAccurate, sDisabled;
	uint32 sRangeX1, sDivider;
	bool sLineVisible;
	uint32 sTargetY, sSourceBase, sSourceStartX, sSrcPixelX;
	int sOutputPtr;
	bool sDisplayCountLatched, sDisplayOutputActive;
	uint32 sDisplayPixelsRemaining;
	bool sHasPrevPixel;
	uint32 sPrevPixelStart, sPrevPixelColor;

	public uint32[] mOutput = new uint32[OutputPitch * OutputHeight] ~ delete _;
	public uint32[] mFrame = new uint32[640 * 528] ~ delete _;
	public int mFrameWidth = 640, mFrameHeight = 448;

	public this(Ps1 sys)
	{
		mSys = sys;
		mThread = new Thread(sys.mSched, this);
		mRender = new GpuRender(this);
		for (int i < 512) mVram2D[i] = null;
		mVram.Allocate(1024 * 1024);
		for (int y < 512) mVram2D[y] = (uint16*)(&mVram.mData[y * 2048]);
		GenerateTables();
		for (int c < 256) mCmdInfo[c] = (uint8)(CommandWords((uint32)c) | (CommandUsesFifo((uint32)c) ? 0x10U : 0U));
	}

	public ~this()
	{
		delete mThread;
		delete mRender;
	}

	// ---- tables (renderer.cpp generateTables) ----
	void GenerateTables()
	{
		int8[16] table = .(-4, 0, -3, 1, 2, -2, 3, -1, -3, 1, -4, 0, 3, -1, 2, -2);
		for (int y < 4)
			for (int x < 4)
				for (int c < 256)
					mDitherTable[(y * 4 + x) * 256 + c] = (uint8)Math.Clamp(c + table[y * 4 + x], 0, 255);

		if (sColorTable == null)
		{
			sColorTable = new GColor[65536];
			for (uint32 a < 2)
				for (uint32 r < 32)
					for (uint32 g < 32)
						for (uint32 b < 32)
						{
							GColor color;
							color.r = (uint8)((r << 3) | (r >> 2));
							color.g = (uint8)((g << 3) | (g >> 2));
							color.b = (uint8)((b << 3) | (b >> 2));
							sColorTable[(a << 15) | (b << 10) | (g << 5) | r] = color;
						}
		}
	}

	public static GColor Color16(uint32 data) => sColorTable[data & 0xffff];

	public void InvalidateTextureCache() { for (int i < 256) mTextureCache[i].tag = 0xffffffff; }
	public void InvalidateCLUTCache() { mClutCacheTag4 = 0xffffffff; mClutCacheTag8 = 0xffffffff; }
	public void InvalidateCache() { InvalidateTextureCache(); InvalidateCLUTCache(); }

	// Cache invalidations must not touch mRender: a texture page change is latched while a polygon is still
	// being assembled in it (ares queues these as separate Render objects). Rendering is synchronous here,
	// so invalidate directly.
	void QueueTextureCacheInvalidation() { InvalidateTextureCache(); }
	void QueueCacheInvalidation() { InvalidateCache(); }

	// ---- timing helpers ----
	uint32 Vtotal()
	{
		if (mInterlace) return mVideoMode ? 313U : 263U;
		return mVideoMode ? 314U : 263U;
	}

	bool HalfLine() => mInterlace && mVcounter + 1 == Vtotal();
	uint32 Vstart() => mRangeY1;
	uint32 Vend() => mRangeY2;
	public bool Hblank() => mHcounter >= HblankStart();
	public bool Vblank() => mVcounter < Vstart() || mVcounter >= Vend();
	bool InterlaceMode() => mVerticalResolution && mInterlace;
	uint64 HtotalNumerator() => mVideoMode ? 6812UL : 6825UL;
	uint32 HtotalDenominator() => 2;
	uint32 HblankStart() => mRangeX2;
	static readonly uint32[5] DotclockDividers = .(10, 8, 5, 4, 7);
	static readonly uint32[5] DisplayWidths = .(256, 320, 512, 640, 368);
	uint32 DisplayWidth() => mHorizontalResolution < 4 ? DisplayWidths[mHorizontalResolution] : DisplayWidths[4];
	uint32 RawDotclockDivider() => mHorizontalResolution < 4 ? DotclockDividers[mHorizontalResolution] : DotclockDividers[4];
	uint32 DotclockDivider() => mDividerPipeline[2];

	// ---- FIFO helpers ----
	bool FifoEmpty => mFifoWrite == mFifoRead;
	uint32 FifoSize => (mFifoWrite - mFifoRead) & FifoPtrMask;
	bool FifoFull => FifoSize >= FifoDepth;

	void FifoWriteWord(uint32 word)
	{
		if (FifoFull) mFifoRead = (mFifoRead + 1) & FifoPtrMask;
		mFifoBuffer[mFifoWrite & (FifoDepth - 1)] = word;
		mFifoWrite = (mFifoWrite + 1) & FifoPtrMask;
	}

	uint32 FifoReadWord()
	{
		uint32 word = mFifoBuffer[mFifoRead & (FifoDepth - 1)];
		mFifoRead = (mFifoRead + 1) & FifoPtrMask;
		return word;
	}

	void FifoReset() { mFifoWrite = 0; mFifoRead = 0; }

	bool QueueEmpty => mQLength == 0;
	uint32 QueueWrite(uint32 value) { mQData[mQLength & 255] = value; mQLength = (mQLength + 1) & 255; return mQLength; }
	void QueueReset() { mQLength = 0; mQCounterX = 0; }

	// ---- io.cpp ----
	bool WriteFifoEmpty()
	{
		if (mMode == .CopyFromVRAM) return true;
		bool collectingPrimitive = !QueueEmpty && mQCommand >= 0x20 && mQCommand <= 0x5f;
		bool latchOccupied = mLatchReady || (mLatchLength != 0 && (mLatchData[0] >> 24) >= 0x20 && (mLatchData[0] >> 24) <= 0x5f);
		return FifoEmpty && !latchOccupied && !collectingPrimitive;
	}

	bool DmaRequest()
	{
		switch (mDmaDirection)
		{
		case 0: return false;
		case 1: return FifoSize + (mLatchReady ? 1U : 0U) <= FifoDepth / 2;
		case 2: return WriteFifoEmpty();
		default: return mMode == .CopyFromVRAM;
		}
	}

	public bool CanReadDMA() => DmaRequest();
	public bool CanWriteDMA() => DmaRequest();
	public uint32 ReadDMA() => ReadWord(0x1f801810);
	public void WriteDMA(uint32 data) { WriteGP0(data, false, true); }

	public override uint32 ReadByte(uint32 address) => 0;
	public override uint32 ReadHalf(uint32 address) => 0;

	public override uint32 ReadWord(uint32 address)
	{
		if (address == 0x1f801810) return ReadGP0();
		if (address == 0x1f801814) return ReadGP1();
		return 0;
	}

	public override void WriteByte(uint32 address, uint32 data) {}
	public override void WriteHalf(uint32 address, uint32 data) {}

	public override void WriteWord(uint32 address, uint32 data)
	{
		if (address == 0x1f801810) { WriteGP0(data); return; }
		if (address == 0x1f801814) { WriteGP1(data); return; }
	}

	// ---- gp0.cpp ----
	uint32 ReadGP0()
	{
		uint32 data = 0;

		if (mMode == .CopyFromVRAM)
		{
			bool isOdd = ((mCopyW * mCopyH) & 1) != 0;
			bool lastLine = mCopyPy == mCopyH - 1;

			for (int loop < 2)
			{
				uint32 x = (mCopyX + mCopyPx) & 1023;
				uint32 y = (mCopyY + mCopyPy) & 511;
				uint32 pixel = mVram2D[y & 511][x & 1023];
				data |= (loop == 0) ? pixel : pixel << 16;
				if (++mCopyPx >= mCopyW + (isOdd && lastLine ? 1U : 0U))
				{
					mCopyPx = 0;
					if (++mCopyPy >= mCopyH)
					{
						mCopyPy = 0;
						mMode = .Normal;
						break;
					}
				}
			}
			mVramReadWord = data;
			mVramReadWordValid = true;

			if (!mVramReadLatchValid && mMode == .CopyFromVRAM)
			{
				mDataReadBuffer = data;
				mVramReadLatchValid = true;
			}
			if (mMode == .Normal)
			{
				uint32 length = mReadTransferFifoLength;
				mReadTransferFifoLength = 0;
				for (uint32 index < length) ExecuteGP0(mReadTransferFifo[index]);
				if (!FifoEmpty) StepFifo();
			}
			return data;
		}

		return mDataReadBuffer;
	}

	static bool CommandUsesFifo(uint32 command)
	{
		if (command == 0x01 || command == 0x02 || command == 0x1f) return true;
		if (command >= 0x20 && command <= 0xdf) return true;
		return command == 0xe1 || command == 0xe2 || command == 0xe6;
	}

	static uint32 CommandWords(uint32 cmd)
	{
		if (cmd == 0x02) return 3;

		if (cmd >= 0x20 && cmd <= 0x3f)
		{
			bool gouraud = (cmd & 0x10) != 0;
			bool quad = (cmd & 0x08) != 0;
			bool textured = (cmd & 0x04) != 0;
			uint32 vertices = quad ? 4U : 3U;
			return gouraud ? (vertices * (textured ? 3U : 2U)) : (1 + vertices * (textured ? 2U : 1U));
		}

		if (cmd >= 0x40 && cmd <= 0x5f) return (cmd & 0x10) != 0 ? 4U : 3U;

		if (cmd >= 0x60 && cmd <= 0x7f)
		{
			uint32 size = (cmd >> 3) & 3;
			bool textured = (cmd & 0x04) != 0;
			if (size == 0) return textured ? 4U : 3U;
			return textured ? 3U : 2U;
		}

		if (cmd >= 0x80 && cmd <= 0x9f) return 4;
		if (cmd >= 0xa0 && cmd <= 0xdf) return 3;

		return 1;
	}

	bool OccupiesFifo(uint32 command) => (mCmdInfo[command] & 0x10) != 0;
	uint32 CommandLength(uint32 word) => (uint32)(mCmdInfo[word >> 24] & 0x0f);

	bool DrawBusy => mPcounter > 0 || mPendingTextureTiming;

	void StepFifo()
	{
		if ((!DrawBusy || !mFillActive) && mLatchReady) ExecuteLatch();
		while ((!DrawBusy || !mFillActive) && !FifoEmpty)
		{
			if (mMode == .CopyFromVRAM) break;
			uint32 word = FifoReadWord();
			ExecuteGP0(word);
		}
	}

	void FinishPendingRender()
	{
		if (!mPendingTextureTiming) return;
		mPcounter += (int32)(mTextureCycles - mTextureCyclesAtQueue);
		mPcounter += (int32)((uint32)((mTextureBlendPixels - mTextureBlendPixelsAtQueue) * (1.298 - 0.858)));
		mPendingTextureTiming = false;
	}

	void ExecuteLatch()
	{
		uint32 length = mLatchLength;
		mLatchReady = false;
		mLatchLength = 0;
		mLatchTarget = 0;
		for (uint32 index < length) ExecuteGP0(mLatchData[index]);
	}

	void WriteGP0(uint32 value, bool isThread = false, bool isDMA = false)
	{
		if (mMode == .Normal && !mFillActive && (mLatchReady || !FifoEmpty)) StepFifo();
		if (mMode == .CopyFromVRAM)
		{
			if (mReadTransferFifoLength < 64)
			{
				mReadTransferFifo[mReadTransferFifoLength++] = value;
			}
			return;
		}

		if (mMode == .CopyToVRAM)
		{
			ExecuteGP0(value);
			return;
		}

		if (!FifoEmpty)
		{
			FifoWriteWord(value);
			return;
		}

		if (mPolylineActive && DrawBusy)
		{
			FifoWriteWord(value);
			return;
		}
		if (!DrawBusy && FifoEmpty && mLatchLength == 0)
		{
			if (QueueEmpty)
			{
				uint32 cmd = value >> 24;
				if (cmd == 0x00) return;
				if (cmd >= 0xe3 && cmd <= 0xe5)
				{
					ExecuteGP0(value);
					return;
				}
				if (!OccupiesFifo(cmd)) return;
			}
			ExecuteGP0(value);
			return;
		}

		if (DrawBusy || mLatchLength != 0)
		{
			if (mLatchReady)
			{
				FifoWriteWord(value);
				return;
			}

			if (mLatchLength == 0)
			{
				uint32 cmd = value >> 24;
				if (cmd == 0x00) return;
				if (cmd >= 0xe3 && cmd <= 0xe5)
				{
					ExecuteGP0(value);
					return;
				}
				if (!OccupiesFifo(cmd)) return;
				mLatchTarget = CommandLength(value);
			}

			mLatchData[mLatchLength++ & 255] = value;
			if (mLatchTarget != 0 && mLatchLength >= mLatchTarget) mLatchReady = true;
			if (mLatchTarget == 0 && mLatchLength >= 3 && (value & 0xf000f000) == 0x50005000) mLatchReady = true;
			return;
		}

		if (mIngressLength == 0)
		{
			uint32 cmd = value >> 24;
			if (cmd >= 0xe3 && cmd <= 0xe5)
			{
				ExecuteGP0(value);
				return;
			}
			if (!OccupiesFifo(cmd)) return;
			mIngressTarget = CommandLength(value);
			mIngressLength = 1;
		}
		else
		{
			mIngressLength++;
		}

		if (mIngressTarget != 0 && mIngressLength >= mIngressTarget)
		{
			mIngressLength = 0; mIngressTarget = 0;
		}
		else if (mIngressTarget == 0 && mIngressLength >= 3 && (value & 0xf000f000) == 0x50005000)
		{
			mIngressLength = 0; mIngressTarget = 0;
		}

		FifoWriteWord(value);
	}

	void SetPalette(uint32 data)
	{
		mTexturePaletteX = (data >> 16) & 0x3f;
		mTexturePaletteY = (data >> 22) & 0x1ff;

		mRender.texturePaletteX = mTexturePaletteX << 4;
		mRender.texturePaletteY = mTexturePaletteY << 0;
	}

	void LatchPage(uint32 data)
	{
		var previousPageBaseX = mTexturePageBaseX;
		var previousPageBaseY = mTexturePageBaseY;
		var previousPageBaseY2 = mTexturePageBaseY2;
		bool previousUses4bpp = mTextureDepth == 0;

		mTexturePageBaseX = (data >> 16) & 15;
		mTexturePageBaseY = ((data >> 20) & 1) != 0;
		mSemiTransparency = (data >> 21) & 3;
		mTextureDepth = (data >> 23) & 3;
		mTexturePageBaseY2 = (((data >> 27) & 1) != 0) && mTexturePageBaseY2Enable;

		bool uses4bpp = mTextureDepth == 0;
		if (previousPageBaseX != mTexturePageBaseX || previousPageBaseY != mTexturePageBaseY
			|| previousPageBaseY2 != mTexturePageBaseY2 || previousUses4bpp != uses4bpp)
		{
			QueueTextureCacheInvalidation();
		}
	}

	void ApplyPageToRender(uint32 data)
	{
		mRender.texturePageBaseX = ((data >> 16) & 15) << 6;
		mRender.texturePageBaseY = (((data >> 20) & 1) << 8) | (mTexturePageBaseY2 ? 1U << 9 : 0U);
		mRender.semiTransparency = (data >> 21) & 3;
		mRender.textureDepth = (data >> 23) & 3;
	}

	void SetPage(uint32 data)
	{
		LatchPage(data);
		ApplyPageToRender(data);
	}

	void ScheduleRender()
	{
		let render = mRender;
		if (mFillActive) StepFill(mFillClocks);
		uint32 cost = render.DrawCycles();
		if (render.command == 0x02 && render.sizeW != 0 && render.sizeH != 0)
		{
			mFillActive = true;
			mFillRestricted = render.interlacedRendering;
			mFillParity = render.activeLineLSB ? 1U : 0;
			mFillX = (uint32)render.v0.x;
			mFillY = (uint32)render.v0.y;
			mFillWidth = (uint32)render.sizeW;
			mFillHeight = (uint32)render.sizeH;
			mFillColor = render.v0.Color.To16();
			mFillClocks = cost < 1 ? 1U : cost;
			mFillElapsed = 0;
			mFillWritten = 0;
		}
		else
		{
			bool textured = (render.command & 4) != 0 && ((render.command >= 0x20 && render.command <= 0x3f)
				|| (render.command >= 0x60 && render.command <= 0x7f));
			if (textured)
			{
				mTextureCyclesAtQueue = mTextureCycles;
				mTextureBlendPixelsAtQueue = mTextureBlendPixels;
				mPendingTextureTiming = true;
			}
			render.Execute();
		}
		mPcounter += (int32)cost;
		if (mPendingTextureTiming && mPcounter == 0) FinishPendingRender();
	}

	void FinishRender()
	{
		ScheduleRender();
		QueueReset();
	}

	static bool IsPolylineTerminator(uint32 data) => (data & 0xf000f000) == 0x50005000;

	void ExecuteGP0(uint32 valueIn)
	{
		uint32 value = valueIn;
		if (mMode == .CopyToVRAM)
		{
			for (int loop < 2)
			{
				uint32 x = (mCopyX + mCopyPx) & 1023;
				uint32 y = (mCopyY + mCopyPy) & 511;
				uint32 pixel = mVram2D[y & 511][x & 1023];
				if ((((pixel >> 15) & 1) != 0 && mCheckMaskBit) == false)
				{
					mVram2D[y & 511][x & 1023] = (uint16)(value | (mForceMaskBit ? 0x8000U : 0));
				}
				value >>= 16;
				if (++mCopyPx >= mCopyW)
				{
					mCopyPx = 0;
					if (++mCopyPy >= mCopyH)
					{
						mCopyPy = 0;
						mMode = .Normal;
						QueueTextureCacheInvalidation();
						break;
					}
				}
			}
			return;
		}

		uint32 command = value >> 24;
		uint32 data = value & 0xffffff;

		if (QueueEmpty)
		{
			mQCommand = command;
		}
		else
		{
			command = mQCommand;
		}

		let render = mRender;
		render.command = command;
		render.dithering = mDithering;
		render.interlacedRendering = mVerticalResolution && mInterlace && !mDrawToDisplay;
		render.activeLineLSB = ((mDisplayStartY + (mDisplayField ? 1U : 0U)) & 1) != 0;
		render.semiTransparency = mSemiTransparency;
		render.checkMaskBit = mCheckMaskBit;
		render.forceMaskBit = mForceMaskBit;
		render.drawingAreaOriginX1 = (int32)mAreaX1;
		render.drawingAreaOriginY1 = (int32)mAreaY1;
		render.drawingAreaOriginX2 = (int32)mAreaX2;
		render.drawingAreaOriginY2 = (int32)mAreaY2;
		render.drawingAreaOffsetX = (int32)(mOffsetXRaw & 0x7ff);
		render.drawingAreaOffsetY = (int32)(mOffsetYRaw & 0x7ff);
		render.textureDepth = mTextureDepth;
		render.texturePageBaseX = mTexturePageBaseX << 6;
		render.texturePageBaseY = ((mTexturePageBaseY ? 1U : 0U) << 8) | ((mTexturePageBaseY2 ? 1U : 0U) << 9);
		render.texturePaletteX = mTexturePaletteX << 4;
		render.texturePaletteY = mTexturePaletteY << 0;
		render.texelMaskX = ~(mTexWinMaskX * 8);
		render.texelMaskY = ~(mTexWinMaskY * 8);
		render.texelOffsetX = (mTexWinOffsetX & mTexWinMaskX) * 8;
		render.texelOffsetY = (mTexWinOffsetY & mTexWinMaskY) * 8;
		render.textureFlipX = mTextureFlipX;
		render.textureFlipY = mTextureFlipY;

		// no operation
		if (command == 0x00) return;

		// clear cache
		if (command == 0x01) { QueueCacheInvalidation(); return; }

		// fill rectangle
		if (command == 0x02)
		{
			if (QueueWrite(value) < 3) return;
			uint32 x = mQData[1] & 0xffff & 0x3f0;
			uint32 y = (mQData[1] >> 16) & 0x1ff;
			uint32 width = (((mQData[2] & 0xffff) & 0x3ff) + 15) & ~15U;
			uint32 height = (mQData[2] >> 16) & 0x1ff;
			render.v0 = default; render.v0.SetColor(mQData[0]); render.v0.SetPointXY((int32)x, (int32)y);
			render.sizeW = (int32)width; render.sizeH = (int32)height;
			FinishRender();
			return;
		}

		if (command == 0x03) return;

		// no operation
		if (command >= 0x04 && command <= 0x1e) return;

		// interrupt request
		if (command == 0x1f)
		{
			mInterrupt = true;
			mSys.mInterrupt.Raise((uint32)Interrupt.Src.GPU);
			return;
		}

		if (command >= 0x20 && command <= 0x3f)
		{
			bool shaded = (command & 0x10) != 0;
			bool textured = (command & 0x04) != 0;
			bool quad = (command & 0x08) != 0;
			uint32 vertices = quad ? 4U : 3U;
			uint32 stride = (shaded ? 1U : 0U) + 1 + (textured ? 1U : 0U);
			uint32 total = shaded ? vertices * stride : 1 + vertices * (stride - (shaded ? 1U : 0U));
			// ares checks per-command lengths; textured quads latch the page after the 2nd vertex
			uint32 length = QueueWrite(value);
			if (textured && quad && !shaded && length == 7) LatchPage(mQData[4]);
			if (textured && quad && shaded && length == 9) LatchPage(mQData[5]);
			if (length < total) return;

			GVertex[4] vs = default;
			for (uint32 i < vertices)
			{
				uint32 ci, pi, ti;
				if (!shaded)
				{
					ci = 0;
					pi = 1 + i * (textured ? 2U : 1U);
					ti = pi + 1;
				}
				else
				{
					ci = i * (textured ? 3U : 2U);
					pi = ci + 1;
					ti = ci + 2;
				}
				vs[i].SetColor(mQData[ci]);
				vs[i].SetPoint(mQData[pi]);
				if (textured) vs[i].SetTexel(mQData[ti]);
			}
			render.v0 = vs[0]; render.v1 = vs[1]; render.v2 = vs[2];
			if (quad) render.v3 = vs[3];
			if (textured)
			{
				uint32 first = shaded ? 2U : 2U;
				SetPalette(mQData[first]);
				uint32 pageWord = shaded ? mQData[5] : mQData[4];
				if (quad) ApplyPageToRender(pageWord);
				else SetPage(pageWord);
			}
			FinishRender();
			return;
		}

		// lines
		if (command >= 0x40 && command <= 0x5f)
		{
			bool shaded = (command & 0x10) != 0;
			bool poly = (command & 0x08) != 0;
			if (!poly)
			{
				uint32 need = shaded ? 4U : 3U;
				if (QueueWrite(value) < need) return;
				if (!shaded)
				{
					render.v0 = default; render.v0.SetColor(mQData[0]); render.v0.SetPoint(mQData[1]);
					render.v1 = default; render.v1.SetColor(mQData[0]); render.v1.SetPoint(mQData[2]);
				}
				else
				{
					render.v0 = default; render.v0.SetColor(mQData[0]); render.v0.SetPoint(mQData[1]);
					render.v1 = default; render.v1.SetColor(mQData[2]); render.v1.SetPoint(mQData[3]);
				}
				FinishRender();
				return;
			}

			// poly-line
			if (mQCounterX != 0 && mQLength == 2 && IsPolylineTerminator(value))
			{
				mPolylineActive = false;
				QueueReset();
				return;
			}
			mPolylineActive = true;
			uint32 length = QueueWrite(value);
			if (!shaded)
			{
				if (length < 3) return;
				render.v0 = default; render.v0.SetColor(mQData[0]); render.v0.SetPoint(mQData[1]);
				render.v1 = default; render.v1.SetColor(mQData[0]); render.v1.SetPoint(mQData[2]);
				ScheduleRender();
				mQData[1] = mQData[2];
				mQLength = 2;
				mQCounterX++;
				return;
			}
			if (length < 4) return;
			render.v0 = default; render.v0.SetColor(mQData[0]); render.v0.SetPoint(mQData[1]);
			render.v1 = default; render.v1.SetColor(mQData[2]); render.v1.SetPoint(mQData[3]);
			ScheduleRender();
			mQData[0] = mQData[2];
			mQData[1] = mQData[3];
			mQLength = 2;
			mQCounterX++;
			return;
		}

		// rectangles
		if (command >= 0x60 && command <= 0x7f)
		{
			uint32 size = (command >> 3) & 3;
			bool textured = (command & 4) != 0;
			uint32 need = (size == 0 ? 2U : 1U) + 1 + (textured ? 1U : 0U);
			if (QueueWrite(value) < need) return;
			render.v0 = default; render.v0.SetColor(mQData[0]); render.v0.SetPoint(mQData[1]);
			if (textured) { render.v0.SetTexel(mQData[2]); SetPalette(mQData[2]); }
			switch (size)
			{
			case 0:
				{
					uint32 sz = mQData[textured ? 3 : 2];
					render.sizeW = (int32)(sz & 0x3ff);
					render.sizeH = (int32)((sz >> 16) & 0x1ff);
				}
			case 1: render.sizeW = 1; render.sizeH = 1;
			case 2: render.sizeW = 8; render.sizeH = 8;
			default: render.sizeW = 16; render.sizeH = 16;
			}
			FinishRender();
			return;
		}

		// copy rectangle (VRAM to VRAM)
		if (command >= 0x80 && command <= 0x9f)
		{
			if (QueueWrite(value) < 4) return;
			InvalidateTextureCache();
			uint32 sourceX = mQData[1] & 0xffff;
			uint32 sourceY = (mQData[1] >> 16) & 0xffff;
			uint32 targetX = mQData[2] & 0xffff;
			uint32 targetY = (mQData[2] >> 16) & 0xffff;
			uint32 width = (mQData[3] & 0xffff) & 0x3ff;
			uint32 height = ((mQData[3] >> 16) & 0xffff) & 0x1ff;
			if (width == 0) width = 1024;
			if (height == 0) height = 512;
			mPcounter += (int32)(uint32)(width * height * 2.172);
			for (uint32 y < height)
			{
				for (uint32 x = 0; x < width; x += 0x80)
				{
					uint16[128] buffer = ?;
					uint32 chunkWidth = 0x80; if ((uint32)(width - x) < 0x80) chunkWidth = (uint32)(width - x);

					for (uint32 cx < chunkWidth)
						buffer[cx] = mVram2D[(y + sourceY) & 511][(x + cx + sourceX) & 1023];

					for (uint32 cx < chunkWidth)
					{
						uint32 pixel = mVram2D[(y + targetY) & 511][(x + cx + targetX) & 1023];
						if (!(((pixel >> 15) & 1) != 0 && mCheckMaskBit))
							mVram2D[(y + targetY) & 511][(x + cx + targetX) & 1023] = (uint16)(buffer[cx] | (mForceMaskBit ? 0x8000U : 0));
					}
				}
			}
			QueueReset();
			return;
		}

		// copy rectangle (CPU to VRAM) / (VRAM to CPU)
		if (command >= 0xa0 && command <= 0xdf)
		{
			if (QueueWrite(value) < 3) return;
			InvalidateTextureCache();
			mCopyX = mQData[1] & 0xffff & 1023;
			mCopyY = ((mQData[1] >> 16) & 0xffff) & 511;
			mCopyW = (mQData[2] & 0xffff) & 1023;
			mCopyH = ((mQData[2] >> 16) & 0xffff) & 511;
			if (mCopyW == 0) mCopyW = 1024;
			if (mCopyH == 0) mCopyH = 512;
			mCopyPx = 0;
			mCopyPy = 0;
			if (command <= 0xbf)
			{
				mMode = .CopyToVRAM;
			}
			else
			{
				mMode = mCopyW != 0 && mCopyH != 0 ? .CopyFromVRAM : .Normal;
				mVramReadLatchValid = false;
				mVramReadWordValid = false;
				mVramReadWord = mSys.mCpu.CycleCount;
				mReadTransferFifoLength = 0;
			}
			QueueReset();
			return;
		}

		// no operation
		if (command == 0xe0) return;

		// draw mode
		if (command == 0xe1)
		{
			var previousPageBaseX = mTexturePageBaseX;
			var previousPageBaseY = mTexturePageBaseY;
			var previousPageBaseY2 = mTexturePageBaseY2;
			bool previousUses4bpp = mTextureDepth == 0;

			mTexturePageBaseX = data & 15;
			mTexturePageBaseY = ((data >> 4) & 1) != 0;
			mSemiTransparency = (data >> 5) & 3;
			mTextureDepth = (data >> 7) & 3;
			mDithering = ((data >> 9) & 1) != 0;
			mDrawToDisplay = ((data >> 10) & 1) != 0;
			mTexturePageBaseY2 = (((data >> 11) & 1) != 0) && mTexturePageBaseY2Enable;
			mTextureFlipX = ((data >> 12) & 1) != 0;
			mTextureFlipY = ((data >> 13) & 1) != 0;

			bool uses4bpp = mTextureDepth == 0;
			if (previousPageBaseX != mTexturePageBaseX || previousPageBaseY != mTexturePageBaseY
				|| previousPageBaseY2 != mTexturePageBaseY2 || previousUses4bpp != uses4bpp)
			{
				QueueTextureCacheInvalidation();
			}
			return;
		}

		// texture window
		if (command == 0xe2)
		{
			mTexWinMaskX = data & 31;
			mTexWinMaskY = (data >> 5) & 31;
			mTexWinOffsetX = (data >> 10) & 31;
			mTexWinOffsetY = (data >> 15) & 31;
			return;
		}

		// set drawing area
		if (command == 0xe3) { mAreaX1 = data & 0x3ff; mAreaY1 = (data >> 10) & 0x3ff; return; }
		if (command == 0xe4) { mAreaX2 = data & 0x3ff; mAreaY2 = (data >> 10) & 0x3ff; return; }
		if (command == 0xe5) { mOffsetXRaw = data & 0x7ff; mOffsetYRaw = (data >> 11) & 0x7ff; return; }

		// mask bit
		if (command == 0xe6)
		{
			mForceMaskBit = (data & 1) != 0;
			mCheckMaskBit = (data & 2) != 0;
			return;
		}
	}

	static int32 Sext11(uint32 v) => (int32)((v & 0x7ff) << 21) >> 21;

	void StepFill(uint32 clocks)
	{
		if (!mFillActive) return;
		mFillElapsed = Math.Min(mFillClocks, mFillElapsed + Math.Min(clocks, mFillClocks));
		uint32 target = (uint32)((uint64)mFillWidth * mFillHeight * mFillElapsed / mFillClocks);

		uint32 written = mFillWritten;
		if (written < target)
		{
			uint32 x = written % mFillWidth;
			uint32 y = written / mFillWidth;
			repeat
			{
				if (!mFillRestricted || (((mFillY + y) & 1) != mFillParity))
					mVram2D[(mFillY + y) & 511][(mFillX + x) & 1023] = (uint16)mFillColor;
				written++;
				if (++x == mFillWidth) { x = 0; y++; }
			}
			while (written < target);
			mFillWritten = written;
		}

		if (mFillElapsed == mFillClocks) mFillActive = false;
	}

	// ---- gp1.cpp ----
	uint32 ReadGP1()
	{
		uint32 data = 0;
		bool readReady = mMode == .CopyFromVRAM && (mVramReadWordValid || (uint32)(mSys.mCpu.CycleCount - mVramReadWord) >= 256);
		data |= mTexturePageBaseX & 15;
		data |= mTexturePageBaseY ? 1U << 4 : 0;
		data |= (mSemiTransparency & 3) << 5;
		data |= (mTextureDepth & 3) << 7;
		data |= mDithering ? 1U << 9 : 0;
		data |= mDrawToDisplay ? 1U << 10 : 0;
		data |= mForceMaskBit ? 1U << 11 : 0;
		data |= mCheckMaskBit ? 1U << 12 : 0;
		data |= (!mInterlace || !mDisplayField) ? 1U << 13 : 0;
		data |= mReverseFlag ? 1U << 14 : 0;
		data |= mTexturePageBaseY2 ? 1U << 15 : 0;
		data |= ((mHorizontalResolution >> 2) & 1) << 16;
		data |= (mHorizontalResolution & 3) << 17;
		data |= mVerticalResolution ? 1U << 19 : 0;
		data |= mVideoMode ? 1U << 20 : 0;
		data |= mColorDepth ? 1U << 21 : 0;
		data |= mInterlace ? 1U << 22 : 0;
		data |= mDisplayDisable ? 1U << 23 : 0;
		data |= mInterrupt ? 1U << 24 : 0;
		data |= DmaRequest() ? 1U << 25 : 0;
		data |= (mMode == .Normal && !mPolylineActive && QueueEmpty && !DrawBusy && !FifoFull) ? 1U << 26 : 0;
		data |= readReady ? 1U << 27 : 0;
		data |= WriteFifoEmpty() ? 1U << 28 : 0;
		data |= (mDmaDirection & 3) << 29;
		bool bit31 = InterlaceMode() ? (((mDisplayStartY + (Vblank() ? 0U : (mDisplayField ? 1U : 0U))) & 1) != 0) : (!Vblank() && (mVcounter & 1) != 0);
		data |= bit31 ? 1U << 31 : 0;
		return data;
	}

	void WriteGP1(uint32 value)
	{
		uint32 command = (value >> 24) & 0x3f;
		uint32 data = value & 0xffffff;

		// soft reset
		if (command == 0x00)
		{
			mTexturePageBaseX = 0; mTexturePageBaseY = false; mSemiTransparency = 0; mTextureDepth = 0;
			mDithering = false; mDrawToDisplay = false; mTexturePageBaseY2 = false; mTextureFlipX = false; mTextureFlipY = false;
			mTexWinMaskX = 0; mTexWinMaskY = 0; mTexWinOffsetX = 0; mTexWinOffsetY = 0;
			mAreaX1 = 0; mAreaY1 = 0; mAreaX2 = 0; mAreaY2 = 0;
			mOffsetXRaw = 0; mOffsetYRaw = 0;
			mForceMaskBit = false; mCheckMaskBit = false;

			FifoReset();
			mIngressLength = 0; mIngressTarget = 0;
			mLatchLength = 0; mLatchTarget = 0; mLatchReady = false;
			QueueReset();
			mPolylineActive = false;
			mCopyPx = 0; mCopyPy = 0;
			mReadTransferFifoLength = 0;
			mMode = .Normal;
			if (mFillActive) { mFillActive = false; mPcounter = 0; }
			mPcounter = Math.Max(0, mPcounter);

			mInterrupt = false;
			mSys.mInterrupt.Lower((uint32)Interrupt.Src.GPU);

			mDisplayDisable = true;
			mDmaDirection = 0;
			mDisplayStartX = 0; mDisplayStartY = 0;
			mRangeX1 = 512; mRangeX2 = 512 + 256 * 10;
			mRangeY1 = 16; mRangeY2 = 16 + 240;

			mHorizontalResolution = 0;
			for (int i < 3) mDividerPipeline[i] = 10;
			mDividerClocks = 0;
			mVerticalResolution = false; mVideoMode = false; mColorDepth = false; mInterlace = false; mReverseFlag = false;

			QueueCacheInvalidation();
			return;
		}

		// reset command buffer
		if (command == 0x01)
		{
			FifoReset();
			mIngressLength = 0; mIngressTarget = 0;
			mLatchLength = 0; mLatchTarget = 0; mLatchReady = false;
			QueueReset();
			mPolylineActive = false;
			mCopyPx = 0; mCopyPy = 0;
			mReadTransferFifoLength = 0;
			mMode = .Normal;
			if (mFillActive) { mFillActive = false; mPcounter = 0; }
			mPcounter = Math.Max(0, mPcounter);
			return;
		}

		// acknowledge interrupt
		if (command == 0x02)
		{
			mInterrupt = false;
			mSys.mInterrupt.Lower((uint32)Interrupt.Src.GPU);
			return;
		}

		// display disable
		if (command == 0x03)
		{
			if (sAccurate) ScanoutFlushPixel(mHcounter);
			mDisplayDisable = (data & 1) != 0;
			return;
		}

		// dma direction
		if (command == 0x04) { mDmaDirection = data & 3; return; }

		// start of display area
		if (command == 0x05)
		{
			mDisplayStartX = (data & 0x3ff) & ~1U; // 16-bit align
			mDisplayStartY = (data >> 10) & 0x1ff;
			return;
		}

		// horizontal display range
		if (command == 0x06) { mRangeX1 = data & 0xfff; mRangeX2 = (data >> 12) & 0xfff; return; }

		// vertical display range
		if (command == 0x07) { mRangeY1 = data & 0x3ff; mRangeY2 = (data >> 10) & 0x3ff; return; }

		// display mode
		if (command == 0x08)
		{
			mHorizontalResolution = (mHorizontalResolution & ~3U) | (data & 3);
			mVerticalResolution = ((data >> 2) & 1) != 0;
			mVideoMode = ((data >> 3) & 1) != 0;
			mColorDepth = ((data >> 4) & 1) != 0;
			mInterlace = ((data >> 5) & 1) != 0;
			mHorizontalResolution = (mHorizontalResolution & ~4U) | (((data >> 6) & 1) << 2);
			mReverseFlag = ((data >> 7) & 1) != 0;
			mDividerClocks = 3;
			return;
		}

		if (command == 0x09) { mTexturePageBaseY2Enable = (data & 1) != 0; return; }

		if (command == 0x20) return;

		// get GPU information
		if (command >= 0x10 && command <= 0x1f)
		{
			uint32 d = data & 0xf;
			uint32 hi = (mVramReadWordValid ? mVramReadWord : mDataReadBuffer);

			if (d == 0x2)
			{
				mDataReadBuffer = (hi & 0xfff00000) | (mTexWinMaskX & 31) | ((mTexWinMaskY & 31) << 5) | ((mTexWinOffsetX & 31) << 10) | ((mTexWinOffsetY & 31) << 15);
				return;
			}
			if (d == 0x3)
			{
				mDataReadBuffer = (hi & 0xfff00000) | (mAreaX1 & 0x3ff) | ((mAreaY1 & 0x3ff) << 10);
				return;
			}
			if (d == 0x4)
			{
				mDataReadBuffer = (hi & 0xfff00000) | (mAreaX2 & 0x3ff) | ((mAreaY2 & 0x3ff) << 10);
				return;
			}
			if (d == 0x5)
			{
				mDataReadBuffer = (hi & 0xffc00000) | (mOffsetXRaw & 0x7ff) | ((mOffsetYRaw & 0x7ff) << 11);
				return;
			}
			if (d == 0x7) { mDataReadBuffer = 2; return; }
			if (d == 0x8) { mDataReadBuffer = 0; return; }
			return;
		}
	}

	// ---- scanout.cpp ----
	uint32 ReadRGB24(uint32 sourceX)
	{
		uint8* row = mVram.mData + sSourceBase;
		if (sourceX <= 2044) return *(uint32*)(row + sourceX) & 0x00ffffff;
		return (uint32)row[sourceX] | ((uint32)row[(sourceX + 1) & 2047] << 8) | ((uint32)row[(sourceX + 2) & 2047] << 16);
	}

	void ScanoutQueue()
	{
		mRefreshed = true;

		sDotclock = mDisplayDotclock;
		sRangeY1 = mRangeY1;
		sRangeY2 = mRangeY2;
		sInterlace = mInterlace;
		sInterleaved = mVerticalResolution && mInterlace;
		sPal = mVideoMode;

		ConvertFrame();
		mSys.mSched.Exit();
	}

	// viewport (ares default, no overscan): NTSC lines 24..248, PAL 31..295; x 608..3168
	void ConvertFrame()
	{
		uint32 activeX1 = 488;
		uint32 activeY1 = sPal ? 20U : 16U;
		uint32 viewX1 = 608, viewX2 = 3168;
		uint32 viewY1 = sPal ? 31U : 24U, viewY2 = sPal ? 295U : 248U;
		int viewWidth = (int)((viewX2 - viewX1 + ClockScale - 1) / ClockScale);
		int viewHeight = (int)((viewY2 - viewY1) * LineScale);
		int offX = (int)((viewX1 - activeX1) / ClockScale);
		int offY = (int)((viewY1 - activeY1) * LineScale);
		mFrameWidth = viewWidth;
		mFrameHeight = viewHeight;
		for (int y < viewHeight)
		{
			int srcRow = (offY + y) * OutputPitch + offX;
			int dst = y * viewWidth;
			for (int x < viewWidth)
			{
				uint32 color = mOutput[srcRow + x];
				uint32 r, g, b;
				if (color < (1U << 24))
				{
					r = color & 255; g = (color >> 8) & 255; b = (color >> 16) & 255;
				}
				else
				{
					uint32 rr = color & 31, gg = (color >> 5) & 31, bb = (color >> 10) & 31;
					r = (rr << 3) | (rr >> 2); g = (gg << 3) | (gg >> 2); b = (bb << 3) | (bb >> 2);
				}
				mFrame[dst + x] = 0xff000000 | (r << 16) | (g << 8) | b;
			}
		}
	}

	void ScanoutLineStart()
	{
		sAccurate = mPixelAccuracy;
		uint32 signalY = mVcounter;
		uint32 activeY1 = sPal ? 20U : 16U;
		uint32 activeY2 = sPal ? 308U : 256U;

		sLineVisible = signalY < 512 && signalY >= sRangeY1 && signalY < sRangeY2 && signalY >= activeY1 && signalY < activeY2;

		if (!sLineVisible) return;

		sDepth = mColorDepth ? 1U : 0U;
		uint32 row = signalY - sRangeY1;

		bool displayField = mField;
		sTargetY = (signalY - activeY1) * LineScale + (sInterleaved ? (displayField ? 1U : 0U) : 0U);

		bool sourceField = mDisplayField;
		uint32 lineStartY = mDisplayStartY;
		uint32 sourceY = (lineStartY + (sInterleaved ? row * 2 + (sourceField ? 1U : 0U) : row)) & 511;
		sSourceBase = sourceY * 2048;
		sSourceStartX = mDisplayStartX;

		sOutputPtr = (int)sTargetY * OutputPitch;
		sSrcPixelX = 0;
		sHasPrevPixel = false;

		uint32 rangeX1 = mRangeX1;
		uint32 rangeX2 = mRangeX2;
		sDisplayCountLatched = false;
		sDisplayOutputActive = false;
		sDisplayPixelsRemaining = 0;

		if (rangeX1 == 0 && rangeX2 > rangeX1)
		{
			sDisplayCountLatched = true;
			sDisplayPixelsRemaining = (((rangeX2 - rangeX1) / DotclockDivider()) + 2) & ~3U;
			sDisplayOutputActive = sDisplayPixelsRemaining != 0;
			if (!sAccurate)
			{
				sRangeX1 = rangeX1;
				sDivider = DotclockDivider();
				sDisabled = mDisplayDisable;
			}
		}

		if (sAccurate && rangeX1 < rangeX2)
		{
			uint32 lineStartX = sSourceStartX;
			uint32 sourceX = (lineStartX * 2 + sSrcPixelX * (sDepth == 0 ? 2U : 3U)) & 2047;
			if (sDepth == 0)
			{
				sPrevPixelColor = (1U << 24) | (((uint32)mVram.mData[sSourceBase + sourceX] | ((uint32)mVram.mData[sSourceBase + ((sourceX + 1) & 2047)] << 8)) & 0x7fff);
			}
			else
			{
				sPrevPixelColor = ReadRGB24(sourceX);
			}
			sSrcPixelX++;
			sPrevPixelStart = 0;
			sHasPrevPixel = true;
		}
	}

	void ScanoutClock(uint32 hclock)
	{
		if (!sLineVisible || sDisplayCountLatched) return;

		uint32 rangeX1 = mRangeX1;
		uint32 rangeX2 = mRangeX2;
		if (hclock < rangeX1) return;

		sSourceStartX = mDisplayStartX;
		sSrcPixelX = 0;
		sHasPrevPixel = false;
		sDisplayCountLatched = true;
		sDisplayPixelsRemaining = rangeX2 > rangeX1 ? (((rangeX2 - rangeX1) / DotclockDivider()) + 2) & ~3U : 0;
		sDisplayOutputActive = sDisplayPixelsRemaining != 0;
		if (!sAccurate)
		{
			sRangeX1 = rangeX1;
			sDivider = DotclockDivider();
			sDisabled = mDisplayDisable;
			return;
		}
		if (mDotcounter != (int32)DotclockDivider()) ScanoutPixel(hclock);
	}

	void ScanoutRenderLine()
	{
		if (!sDisplayCountLatched || !sDisplayOutputActive || sTargetY >= (uint32)OutputHeight) return;

		uint32 first = Math.Max(sRangeX1, 488U);
		uint32 last = sPal ? 3300U : 3288U;
		if (first >= last || sDivider == 0) return;

		uint32 firstX = (first - 488) / ClockScale;
		uint32 lastX = (last - 488) / ClockScale;
		uint32 hclock = 488 + firstX * ClockScale + ClockScale - 1;
		if (hclock < sRangeX1)
		{
			firstX++;
			hclock += ClockScale;
		}
		if (firstX >= lastX) return;

		uint32 startPixel = sRangeX1 / sDivider;
		uint32 sourcePixel = hclock / sDivider - startPixel;
		uint32 phase = hclock % sDivider;
		uint32 pixelBytes = sDepth == 0 ? 2U : 3U;
		uint32 sourceX = (sSourceStartX * 2 + sourcePixel * pixelBytes) & 2047;
		uint32 blank = sDepth == 0 ? 1U << 24 : 0U;
		for (uint32 x = firstX; x < lastX; x++)
		{
			if (sourcePixel >= sDisplayPixelsRemaining) break;
			uint32 color = sDisabled ? blank : sDepth == 0
				? (1U << 24) | (uint32)(mVram2D[sSourceBase >> 11][sourceX >> 1] & 0x7fff)
				: ReadRGB24(sourceX);
			mOutput[sOutputPtr + (int)x] = color;
			if (!sInterleaved && sTargetY + 1 < (uint32)OutputHeight) mOutput[sOutputPtr + OutputPitch + (int)x] = color;
			phase += ClockScale;
			if (phase >= sDivider)
			{
				phase -= sDivider;
				sourcePixel++;
				sourceX = (sourceX + pixelBytes) & 2047;
			}
		}
	}

	void ScanoutFlushPixel(uint32 hclock)
	{
		if (!sLineVisible || !sHasPrevPixel || !sDisplayOutputActive) return;
		uint32 activeX1 = 488;
		uint32 activeX2 = sPal ? 3300U : 3288U;
		uint32 start = Math.Max(sPrevPixelStart, mRangeX1);
		start = Math.Max(start, activeX1);
		uint32 end = Math.Min(hclock, activeX2);
		if (end > start && sTargetY < (uint32)OutputHeight)
		{
			uint32 first = (start - activeX1) / ClockScale;
			uint32 last = (end - activeX1) / ClockScale;
			uint32 color = mDisplayDisable ? (sDepth == 0 ? 1U << 24 : 0U) : sPrevPixelColor;
			if (last > first)
			{
				if (!sInterleaved && sTargetY + 1 < (uint32)OutputHeight)
				{
					for (uint32 x = first; x < last; x++)
					{
						mOutput[sOutputPtr + (int)x] = color;
						mOutput[sOutputPtr + OutputPitch + (int)x] = color;
					}
				}
				else
				{
					for (uint32 x = first; x < last; x++) mOutput[sOutputPtr + (int)x] = color;
				}
			}
		}
		sPrevPixelStart = hclock;
	}

	void ScanoutPixel(uint32 hclock)
	{
		uint32 rangeX1 = mRangeX1;
		if (hclock < rangeX1)
		{
			if (sHasPrevPixel) sPrevPixelStart = hclock;
			return;
		}
		if (!sDisplayOutputActive) return;

		bool consume = sHasPrevPixel && hclock > sPrevPixelStart;
		ScanoutFlushPixel(hclock);
		if (consume)
		{
			if (sDisplayPixelsRemaining != 0) --sDisplayPixelsRemaining;
			if (sDisplayPixelsRemaining == 0) sDisplayOutputActive = false;
		}
		if (!sDisplayOutputActive) return;

		uint32 lineStartX = sSourceStartX;
		uint32 sourceX = (lineStartX * 2 + sSrcPixelX * (sDepth == 0 ? 2U : 3U)) & 2047;
		if (sDepth == 0)
		{
			sPrevPixelColor = (1U << 24) | (uint32)(mVram2D[sSourceBase >> 11][sourceX >> 1] & 0x7fff);
		}
		else
		{
			sPrevPixelColor = ReadRGB24(sourceX);
		}

		sPrevPixelStart = hclock;
		sHasPrevPixel = true;
		sSrcPixelX++;
	}

	void ScanoutLineEnd()
	{
		if (!sLineVisible) return;
		if (sAccurate) ScanoutFlushPixel(sPal ? 3300U : 3288U);
		else ScanoutRenderLine();

		sHasPrevPixel = false;
		sDisplayOutputActive = false;
		sDisplayPixelsRemaining = 0;
	}

	void ScanoutPower()
	{
		sDepth = 0; sDotclock = 10; sRangeY1 = 16; sRangeY2 = 256;
		sInterlace = false; sInterleaved = false; sPal = false; sAccurate = false; sDisabled = true;
		sRangeX1 = 0; sDivider = 10; sLineVisible = false; sTargetY = 0; sSourceBase = 0; sSourceStartX = 0; sSrcPixelX = 0;
		sOutputPtr = 0; sDisplayCountLatched = false; sDisplayOutputActive = false; sDisplayPixelsRemaining = 0;
		sHasPrevPixel = false; sPrevPixelStart = 0; sPrevPixelColor = 0;
	}

	// ---- gpu.cpp ----
	public void Main()
	{
		uint32 htotal = NextHtotal();
		uint32 timerHblankClock = Math.Min(HblankStart(), htotal);
		mHcounter = 0;

		mDotcounter = 0;
		mHblankClock = timerHblankClock;
		mHblankFired = timerHblankClock >= htotal;
		ScanoutLineStart();

		StepClocks(htotal);
		mHcounter = htotal;
		ScanoutLineEnd();
		mSys.mTimer.Hsync(false);
		mHcounter = 0;

		bool frameEnd = ++mVcounter >= Vtotal();
		if (frameEnd)
		{
			mVcounter = 0;
			mField = !mField;
			Frame();
		}

		if (mVcounter == Vstart())
		{
			mSys.mTimer.Vsync(false);
			mSys.mInterrupt.Lower((uint32)Interrupt.Src.Vblank);
		}

		if (mVcounter == Vend() && !mSys.mInterrupt.mSrc[0].line)
		{
			mDisplayField = mInterlace ? !mField : false;
			mSys.mTimer.Vsync(true);
			mSys.mInterrupt.Raise((uint32)Interrupt.Src.Vblank);
			ScanoutQueue();
		}

		if (frameEnd)
		{
			if (!mRefreshed) ScanoutQueue();
			mRefreshed = false;
		}
	}

	uint32 NextHtotal()
	{
		uint32 scale = HalfLine() ? 1U : 2U;
		uint64 numerator = HtotalNumerator() * scale + mHtotalRemainder;
		uint32 denominator = HtotalDenominator() * 2;
		uint32 htotal = (uint32)(numerator / denominator);
		mHtotalRemainder = (uint32)(numerator % denominator);
		return htotal;
	}

	void Frame()
	{
		mDisplayDotclock = DotclockDivider();
		mDisplayWidth = DisplayWidth();

		if (mVerticalResolution && mInterlace)
		{
			mDisplayHeight = mVideoMode ? 512U : 480U;
			mDisplayInterlace = true;
		}
		else
		{
			mDisplayHeight = mVideoMode ? 256U : 240U;
			mDisplayInterlace = false;
		}
	}

	static void AdvanceCounter(ref int32 counter, uint32 stepClocks, uint32 div)
	{
		if (div == 0) return;
		if (counter < (int32)div)
		{
			uint32 first = div - (uint32)counter;
			if (stepClocks < first) counter += (int32)stepClocks;
			else counter = (int32)((stepClocks - first) % div);
		}
		else
		{
			uint32 first = (16 - (uint32)counter) + div;
			if (stepClocks < first) counter = (counter + (int32)stepClocks) & 15;
			else counter = (int32)((stepClocks - first) % div);
		}
	}

	uint64 OtherDeadline(bool skipDMAWait)
	{
		let cpu = mSys.mCpu;
		uint64 dmaDeadline = skipDMAWait ? cpu.mThread.mClock : mSys.mDma.mThread.mClock;
		uint64 deadline = Math.Min(cpu.mThread.mClock, dmaDeadline);
		deadline = Math.Min(deadline, mSys.mSpu.ClockOrMax);
		deadline = Math.Min(deadline, mSys.mMdec.ClockOrMax);
		return deadline;
	}

	void StepClocks(uint32 clocksIn)
	{
		var clocks = clocksIn;
		const uint32 SyncQuantum = 128;
		double clocksPerTime = 1.0 / (double)mThread.mScalar;
		bool timerDotclock = mSys.mTimer.mTimers[0].clock;
		bool needsPixelStepping = timerDotclock || sLineVisible || mDividerClocks != 0;

		if (needsPixelStepping)
		{
			uint32 syncClocks = 0;
			bool skipDMAWait = false;
			while (clocks != 0)
			{
				timerDotclock = mSys.mTimer.mTimers[0].clock;
				bool stableSpan = sLineVisible && mDividerClocks == 0
					&& (sDisplayCountLatched || (!sAccurate && !timerDotclock));
				uint32 stepClocks = clocks;
				if (sLineVisible)
				{
					if (syncClocks == 0)
					{
						skipDMAWait = mSys.mDma.CanSkipWait();
						uint64 deadline = OtherDeadline(skipDMAWait);
						syncClocks = 1;
						if (deadline >= mThread.mClock)
						{
							uint64 delta = deadline - mThread.mClock;
							if (delta >= (uint64)clocks * mThread.mScalar)
							{
								syncClocks = clocks;
							}
							else
							{
								uint32 ticks = (uint32)((double)delta * clocksPerTime);
								while ((uint64)ticks * mThread.mScalar > delta) --ticks;
								while ((uint64)(ticks + 1) * mThread.mScalar <= delta) ++ticks;
								syncClocks = ticks + 1;
							}
						}
					}
					stepClocks = Math.Min(stepClocks, syncClocks);
					if (!sDisplayCountLatched)
					{
						uint32 start = mRangeX1;
						stepClocks = Math.Min(stepClocks, start > mHcounter ? start - mHcounter : 1U);
					}
				}
				if (mDividerClocks != 0 || mFillActive || (mPcounter == 0 && (mLatchReady || !FifoEmpty))) stepClocks = 1;
				if (mPcounter > 0) stepClocks = Math.Min(stepClocks, (uint32)mPcounter);
				if (mDividerClocks == 0 && !stableSpan)
				{
					uint32 div = DotclockDivider();
					if (div == 0) div = 1;
					uint32 toMatch = mTimerDotcounter < (int32)div ? div - (uint32)mTimerDotcounter : (16 - (uint32)mTimerDotcounter) + div;
					stepClocks = Math.Min(stepClocks, toMatch);
					uint32 displayMatch = mDotcounter < (int32)div ? div - (uint32)mDotcounter : 16 - (uint32)mDotcounter + div;
					stepClocks = Math.Min(stepClocks, displayMatch);
				}
				if (!mHblankFired && mHcounter < mHblankClock) stepClocks = Math.Min(stepClocks, (uint32)(mHblankClock - mHcounter));

				clocks -= stepClocks;
				if (stableSpan)
				{
					uint32 div = DotclockDivider();
					if (div == 0) div = 1;
					if (sAccurate)
					{
						uint32 first = mDotcounter < (int32)div ? div - (uint32)mDotcounter : 16 - (uint32)mDotcounter + div;
						uint32 end = mHcounter + stepClocks;
						for (uint32 edge = mHcounter + first; edge <= end; edge += div) ScanoutPixel(edge);
					}

					if (timerDotclock)
					{
						uint32 timerFirst = mTimerDotcounter < (int32)div ? div - (uint32)mTimerDotcounter : 16 - (uint32)mTimerDotcounter + div;
						if (stepClocks >= timerFirst) mSys.mTimer.mTimers[0].Step(1 + (stepClocks - timerFirst) / div);
					}
					AdvanceCounter(ref mDotcounter, stepClocks, div);
					AdvanceCounter(ref mTimerDotcounter, stepClocks, div);
					if (!sDisplayCountLatched) ScanoutClock(mHcounter + stepClocks);
				}
				else
				{
					if (mDividerClocks != 0) AdvanceDivider();
					mDotcounter = (mDotcounter + (int32)stepClocks) & 15;
					mTimerDotcounter = (mTimerDotcounter + (int32)stepClocks) & 15;

					if (sLineVisible) ScanoutClock(mHcounter + stepClocks);

					uint32 displayDiv = DotclockDivider();
					if (displayDiv == 0) displayDiv = 1;

					if (mDotcounter == (int32)displayDiv)
					{
						uint32 pixelClock = mHcounter + stepClocks;
						mDotcounter = 0;
						if (sLineVisible && sAccurate) ScanoutPixel(pixelClock);
					}

					uint32 timerDiv = DotclockDivider();
					if (timerDiv == 0) timerDiv = 1;
					if (mTimerDotcounter == (int32)timerDiv)
					{
						mTimerDotcounter = 0;
						if (timerDotclock) mSys.mTimer.mTimers[0].Step();
					}
				}

				mHcounter += stepClocks;

				if (!mHblankFired && mHcounter >= mHblankClock)
				{
					mHblankFired = true;
					mSys.mTimer.Hsync(true);
				}

				if (mFillActive) StepFill(stepClocks);
				mThread.Step(stepClocks);

				if (sLineVisible) mSys.mDma.SkipBusWait(mThread.mClock, skipDMAWait);
				mPcounter -= (int32)stepClocks;
				if (mPcounter < 0) mPcounter = 0;
				if (mPcounter == 0) FinishPendingRender();
				if (mPcounter == 0 && (mLatchReady || !FifoEmpty))
				{
					StepFifo();
					if (sLineVisible) syncClocks = stepClocks;
				}
				if (sLineVisible)
				{
					syncClocks -= stepClocks;
					if (syncClocks == 0)
					{
						mThread.Synchronize();
					}
				}
				else
				{
					mThread.Synchronize();
				}
			}
			return;
		}

		while (clocks != 0)
		{
			if (mDividerClocks != 0) { StepClocks(clocks); return; }
			uint32 stepClocks = Math.Min(clocks, SyncQuantum);
			if (mPcounter > 0) stepClocks = Math.Min(stepClocks, (uint32)mPcounter);
			if (!mHblankFired && mHcounter + stepClocks > mHblankClock) stepClocks = mHblankClock - mHcounter;
			clocks -= stepClocks;

			uint32 displayDiv = DotclockDivider();
			AdvanceCounter(ref mDotcounter, stepClocks, displayDiv);

			uint32 timerDiv = DotclockDivider();
			AdvanceCounter(ref mTimerDotcounter, stepClocks, timerDiv);

			mHcounter += stepClocks;

			if (!mHblankFired && mHcounter >= mHblankClock)
			{
				mHblankFired = true;
				mSys.mTimer.Hsync(true);
			}

			if (mFillActive) StepFill(stepClocks);
			mThread.Step(stepClocks);
			mPcounter -= (int32)stepClocks;
			if (mPcounter < 0) mPcounter = 0;
			if (mPcounter == 0) FinishPendingRender();
			if (mPcounter == 0 && (mLatchReady || !FifoEmpty)) StepFifo();
			mThread.Synchronize();
		}
	}

	void AdvanceDivider()
	{
		mDividerPipeline[2] = mDividerPipeline[1];
		mDividerPipeline[1] = mDividerPipeline[0];
		mDividerPipeline[0] = RawDotclockDivider();
		--mDividerClocks;
	}

	public void Power(bool reset)
	{
		mThread.Create(mSys.GpuFrequency);
		mRefreshed = false;

		for (uint32 i = 0; i < mVram.mSize; i += 4) mVram.WriteWord(i, mSys.Rnd());
		mDisplayDotclock = 10; mDisplayWidth = 256; mDisplayHeight = 240; mDisplayInterlace = false;

		// io = {}
		mMode = .Normal;
		mDividerPipeline[0] = 10; mDividerPipeline[1] = 10; mDividerPipeline[2] = 10;
		mDividerClocks = 0; mField = false; mDisplayField = false; mHcounter = 0; mVcounter = 0; mHtotalRemainder = 0;
		mPcounter = 0; mDotcounter = 0; mTimerDotcounter = 0; mHblankClock = 0; mHblankFired = false;
		mCopyX = 0; mCopyY = 0; mCopyW = 0; mCopyH = 0; mCopyPx = 0; mCopyPy = 0;
		mTexturePageBaseX = 0; mTexturePageBaseY = false; mSemiTransparency = 0; mTextureDepth = 0;
		mDithering = false; mDrawToDisplay = false; mTexturePageBaseY2 = false; mTexturePageBaseY2Enable = false;
		mTextureFlipX = false; mTextureFlipY = false;
		mTexWinMaskX = 0; mTexWinMaskY = 0; mTexWinOffsetX = 0; mTexWinOffsetY = 0;
		mAreaX1 = 0; mAreaY1 = 0; mAreaX2 = 0; mAreaY2 = 0; mOffsetXRaw = 0; mOffsetYRaw = 0;
		mForceMaskBit = false; mCheckMaskBit = false; mInterrupt = false; mDisplayDisable = true; mDmaDirection = 0;
		mDisplayStartX = 0; mDisplayStartY = 0;
		mRangeX1 = 512; mRangeX2 = 512 + 256 * 10; mRangeY1 = 16; mRangeY2 = 16 + 240;
		mHorizontalResolution = 0; mVerticalResolution = false; mVideoMode = false; mColorDepth = false; mInterlace = false; mReverseFlag = false;
		mDataReadBuffer = 0; mVramReadWord = 0; mVramReadWordValid = false; mVramReadLatchValid = false;
		mReadTransferFifoLength = 0; mTexturePaletteX = 0; mTexturePaletteY = 0; mPolylineActive = false;

		mPendingTextureTiming = false;
		mFillActive = false; mFillRestricted = false;
		FifoReset();
		mIngressLength = 0; mIngressTarget = 0;
		mLatchLength = 0; mLatchTarget = 0; mLatchReady = false;
		mQLength = 0; mQCounterX = 0; mQCommand = 0;

		Frame();
		mTextureCycles = 0; mTextureBlendPixels = 0;
		InvalidateCache();
		ScanoutPower();
	}
}
