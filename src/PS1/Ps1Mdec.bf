// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
using System;

namespace BeefEmu.PS1;

class RingQueue<T> where T : struct
{
	T[] mBuf;
	int mHead, mCount;

	public this(int capacity) { mBuf = new T[capacity]; }
	public ~this() { delete mBuf; }

	public int Size => mCount;
	public int Capacity => mBuf.Count;
	public bool Empty => mCount == 0;
	public bool Full => mCount == mBuf.Count;

	public bool Write(T v)
	{
		if (Full) return false;
		mBuf[(mHead + mCount) % mBuf.Count] = v;
		mCount++;
		return true;
	}

	public T Read(T fallback)
	{
		if (mCount == 0) return fallback;
		let v = mBuf[mHead];
		mHead = (mHead + 1) % mBuf.Count;
		mCount--;
		return v;
	}

	public void Flush() { mHead = 0; mCount = 0; }
}

// Macroblock decoder (ares ps1/mdec).
class Mdec : MemDevice, IThreadMain
{
	enum Mode : uint32 { Idle, DecodeMacroblock, SetQuantTable, SetScaleTable }

	static readonly uint8[64] sZagzig = .(
		0, 1, 8, 16, 9, 2, 3, 10,
		17, 24, 32, 25, 18, 11, 4, 5,
		12, 19, 26, 33, 40, 48, 41, 34,
		27, 20, 13, 6, 7, 14, 21, 28,
		35, 42, 49, 56, 57, 50, 43, 36,
		29, 22, 15, 23, 30, 37, 44, 51,
		58, 59, 52, 45, 38, 31, 39, 46,
		53, 60, 61, 54, 47, 55, 62, 63);

	Ps1 mSys;
	public Thread mThread;
	public uint64 ClockOrMax => mThread.mClock;

	RingQueue<uint16> mInput = new .(64) ~ delete _;
	RingQueue<uint32> mOutput = new .(32) ~ delete _;

	uint32 mRemaining;
	uint32 mCurrentBlock;
	uint32 mOutputMaskBit;
	bool mOutputSigned;
	uint32 mOutputDepth;
	bool mOutputRequest, mInputRequest;

	uint32[256] mPix;

	Mode mMode;
	bool mResetPending;
	uint32 mOffset;
	uint32 mOutputWord;

	uint8[64] mLuma;
	uint8[64] mChroma;
	int16[64] mScale;
	int16[64] mCr, mCb, mY0, mY1, mY2, mY3;

	public this(Ps1 sys)
	{
		mSys = sys;
		mThread = new Thread(sys.mSched, this);
	}

	public ~this() { delete mThread; }

	public void Power(bool reset)
	{
		mThread.Create(mSys.Frequency);
		mInput.Flush();
		mOutput.Flush();
		mRemaining = 0; mCurrentBlock = 0; mOutputMaskBit = 0; mOutputSigned = false; mOutputDepth = 0;
		mOutputRequest = false; mInputRequest = false;
		mMode = .Idle;
		mResetPending = false;
		mOffset = 0;
		mOutputWord = 0;
		mLuma = default; mChroma = default; mScale = default;
		mCr = default; mCb = default; mY0 = default; mY1 = default; mY2 = default; mY3 = default;
	}

	public void Main()
	{
		mResetPending = false;
		ProcessInput();
		if (mMode == .Idle) { Step(128); return; }

		if (mMode == .DecodeMacroblock)
		{
			bool decoded = DecodeMacroblock();
			if (mResetPending) return;
			if (!decoded || mRemaining == 0)
			{
				mMode = .Idle;
				ProcessInput();
			}
		}
		Step(128);
	}

	void Step(uint32 clocks)
	{
		mThread.Step(clocks);
		mThread.Synchronize();
	}

	static int32 SClamp(int32 v, int32 bits)
	{
		int32 hi = (1 << (bits - 1)) - 1;
		int32 lo = -(1 << (bits - 1));
		return v < lo ? lo : v > hi ? hi : v;
	}

	static int32 SClip(int32 v, int32 bits)
	{
		let shift = 32 - bits;
		return (v << shift) >> shift;
	}

	// ---- decoder ----
	bool DecodeMacroblock()
	{
		if (mOutputDepth <= 1)
		{
			mCurrentBlock = 4;
			if (!DecodeBlock(&mY0[0], &mLuma[0])) return false;
			ConvertY(&mY0[0]);
		}

		if (mOutputDepth >= 2)
		{
			mCurrentBlock = 4;
			if (!DecodeBlock(&mCr[0], &mChroma[0])) return false;
			mCurrentBlock = 5;
			if (!DecodeBlock(&mCb[0], &mChroma[0])) return false;
			mCurrentBlock = 0;
			if (!DecodeBlock(&mY0[0], &mLuma[0])) return false;
			mCurrentBlock = 1;
			if (!DecodeBlock(&mY1[0], &mLuma[0])) return false;
			mCurrentBlock = 2;
			if (!DecodeBlock(&mY2[0], &mLuma[0])) return false;
			mCurrentBlock = 3;
			if (!DecodeBlock(&mY3[0], &mLuma[0])) return false;

			ConvertYUV(&mY0[0], 0, 0);
			ConvertYUV(&mY1[0], 8, 0);
			ConvertYUV(&mY2[0], 0, 8);
			ConvertYUV(&mY3[0], 8, 8);
		}

		if (mOutputDepth == 0)
		{
			for (int index = 0; index < 64; index += 8)
			{
				uint32 w = 0;
				for (int k < 8)
				{
					uint32 nib = (mPix[index + k] + 8) >> 4; if (nib > 15) nib = 15;
					w |= nib << (int32)(k * 4);
				}
				WriteOutputFifo(w);
			}
		}

		if (mOutputDepth == 1)
		{
			for (int index = 0; index < 64; index += 4)
			{
				uint32 a = mPix[index + 0] << 0;
				uint32 b = mPix[index + 1] << 8;
				uint32 c = mPix[index + 2] << 16;
				uint32 d = mPix[index + 3] << 24;
				WriteOutputFifo(a | b | c | d);
			}
		}

		if (mOutputDepth == 3)
		{
			for (uint32 index = 0; index < 256; index += 2)
			{
				uint32 source = (index / 128) * 128 + ((index / 64) % 2) * 8 + ((index % 64) / 8) * 16 + index % 8;
				uint32 a = Pack15(mPix[source + 0]) << 0 | mOutputMaskBit << 15;
				uint32 b = Pack15(mPix[source + 1]) << 16 | mOutputMaskBit << 31;
				WriteOutputFifo(a | b);
			}
		}

		if (mOutputDepth == 2)
		{
			uint32 index = 0;
			uint32 state = 0;
			uint32 rgb = 0;
			while (index < 256)
			{
				switch (state)
				{
				case 0:
					rgb = Pixel(index++);
				case 1:
					rgb |= Pixel(index) << 24;
					WriteOutputFifo(rgb);
					rgb = Pixel(index++) >> 8;
				case 2:
					rgb |= Pixel(index) << 16;
					WriteOutputFifo(rgb);
					rgb = Pixel(index++) >> 16;
				case 3:
					rgb |= Pixel(index++) << 8;
					WriteOutputFifo(rgb);
				}
				state = (state + 1) & 3;
			}
		}
		return true;
	}

	static uint32 Pack15(uint32 color)
	{
		uint32 r = (((color >> 0) & 255) + 4) >> 3; if (r > 31) r = 31;
		uint32 g = (((color >> 8) & 255) + 4) >> 3; if (g > 31) g = 31;
		uint32 b = (((color >> 16) & 255) + 4) >> 3; if (b > 31) b = 31;
		return r | g << 5 | b << 10;
	}

	uint32 Pixel(uint32 index)
	{
		uint32 source = (index / 128) * 128 + ((index / 64) % 2) * 8 + ((index % 64) / 8) * 16 + index % 8;
		return mPix[source];
	}

	static int32 Quantize(int32 value, int32 factor, bool dc)
	{
		if (factor == 0) return value * 32;
		int32 coefficient = (dc ? value * factor : (value * factor) >> 3) * 16;
		if (value != 0) coefficient += value < 0 ? 8 : -8;
		return coefficient;
	}

	bool DecodeBlock(int16* block, uint8* table)
	{
		Step(mOutputDepth <= 1 ? 2688U : 448U);
		for (int n < 64) block[n] = 0;

		uint16 dct = 0;
		if (!ReadInputFifo(out dct)) return false;
		// skip block padding
		while (dct == 0xfe00)
			if (!ReadInputFifo(out dct)) return false;

		int32 current = SClip((int32)dct, 10); // direct current
		uint32 qfactor = (uint32)dct >> 10; // quantization factor

		int32 value = table[0] != 0 ? Quantize(current, table[0], true) : 0;
		for (uint32 n = 0; n < 64;)
		{
			if (qfactor == 0) value = current * 32;
			value = SClamp(value, 15);

			if (qfactor > 0) block[sZagzig[n]] = (int16)value;
			else block[n] = (int16)value;

			if (n == 63) break;

			uint16 rle = 0;
			if (!ReadInputFifo(out rle)) return false;
			current = SClip((int32)rle, 10);
			n += ((uint32)rle >> 10) + 1;
			if (n >= 64) break;

			value = Quantize(current, (int32)table[n] * (int32)qfactor, false);
		}

		int16[64] array = default;
		DecodeIDCT(0, block, &array[0]);
		DecodeIDCT(1, &array[0], block);
		return true;
	}

	void DecodeIDCT(int pass, int16* source, int16* target)
	{
		for (int x < 8)
		{
			for (int y < 8)
			{
				int32 sum = 0;
				for (int z < 8)
					sum += (int32)source[y + z * 8] * (int32)(mScale[x + z * 8] >> 3);
				if (pass == 0) target[x + y * 8] = (int16)((sum + 0x4000) >> 15);
				else target[x + y * 8] = (int16)SClamp(SClip((sum + 0x4000) >> 15, 9), 8);
			}
		}
	}

	void ConvertY(int16* luma)
	{
		for (int y < 8)
		{
			for (int x < 8)
			{
				int32 Y = SClip((int32)luma[x + y * 8], 10);
				mPix[x + y * 8] = (uint8)(SClamp(Y, 8) + (mOutputSigned ? 0 : 128));
			}
		}
	}

	void ConvertYUV(int16* luma, int bx, int by)
	{
		for (int y < 8)
		{
			for (int x < 8)
			{
				int32 Y = luma[x + y * 8];
				int32 Cb = mCb[((x + bx) >> 1) + ((y + by) >> 1) * 8];
				int32 Cr = mCr[((x + bx) >> 1) + ((y + by) >> 1) * 8];

				int32 R = Y + (int32)(1.402 * (double)Cr);
				int32 G = Y + (int32)(-0.3437 * (double)Cb - 0.7143 * (double)Cr);
				int32 B = Y + (int32)(1.772 * (double)Cb);

				uint8 r = (uint8)(SClamp(R, 8) + (mOutputSigned ? 0 : 128));
				uint8 g = (uint8)(SClamp(G, 8) + (mOutputSigned ? 0 : 128));
				uint8 b = (uint8)(SClamp(B, 8) + (mOutputSigned ? 0 : 128));

				mPix[(x + bx) + (y + by) * 16] = (uint32)r << 0 | (uint32)g << 8 | (uint32)b << 16;
			}
		}
	}

	// ---- io ----
	public bool CanReadDMA() => mOutputRequest && !mOutput.Empty;
	public bool CanWriteDMA() => mInputRequest && mInput.Empty;
	public uint32 ReadDMA() => ReadWord(0x1f801820);

	public uint32 DmaAddress(uint32 address)
	{
		if (mOutputDepth < 2) return address;
		uint32 rowWords = mOutputDepth == 3 ? 4U : 6U;
		uint32 blockWords = rowWords * 8;
		uint32 word = mOutputWord;
		uint32 block = word / blockWords;
		uint32 within = word % blockWords;
		uint32 destination = (block / 2) * blockWords * 2 + (within / rowWords) * rowWords * 2 + (block % 2) * rowWords + within % rowWords;
		return address + (destination - word) * 4;
	}

	public void WriteDMA(uint32 data) { WriteWord(0x1f801820, data); }

	public override uint32 ReadByte(uint32 address) => 0;
	public override uint32 ReadHalf(uint32 address) => 0;

	public override uint32 ReadWord(uint32 address)
	{
		uint32 data = 0;

		if (address == 0x1f801820)
		{
			bool available = !mOutput.Empty;
			data = mOutput.Read(0);
			if (available && mOutputDepth >= 2) mOutputWord = (mOutputWord + 1) % (mOutputDepth == 3 ? 128U : 192U);
			if (mOutput.Empty) ProcessInput();
			return data;
		}

		if (address == 0x1f801824)
		{
			data = (uint32)(((int32)(mRemaining / 2) - 1) & 0xffff);
			uint32 cb = mCurrentBlock;
			if (!mOutput.Empty && mOutputDepth >= 2) cb = (mOutputWord / (mOutputDepth == 3 ? 32U : 48U)) & 7;
			data |= (cb & 7) << 16;
			data |= mOutputMaskBit << 23;
			data |= (mOutputSigned ? 1U : 0) << 24;
			data |= mOutputDepth << 25;
			data |= (CanReadDMA() ? 1U : 0) << 27;
			data |= (CanWriteDMA() ? 1U : 0) << 28;
			data |= (mMode != .Idle ? 1U : 0) << 29;
			data |= (mInput.Size >= 64 ? 1U : 0) << 30;
			data |= (mOutput.Empty ? 1U : 0) << 31;
			return data;
		}
		return data;
	}

	public override void WriteByte(uint32 address, uint32 data) {}
	public override void WriteHalf(uint32 address, uint32 data) {}

	void ProcessInput()
	{
		while (mMode != .DecodeMacroblock && mInput.Size >= 2)
		{
			if (mMode == .Idle && !mOutput.Empty) break;
			uint32 data = mInput.Read(0);
			data |= (uint32)mInput.Read(0) << 16;
			if (mMode == .Idle)
			{
				switch (data >> 29)
				{
				case 1:
					mMode = .DecodeMacroblock;
					mOffset = 0;
					mOutputWord = 0;
					mRemaining = (data & 0xffff) * 2;
					if (mRemaining == 0) mMode = .Idle;
				case 2:
					mMode = .SetQuantTable;
					mOffset = 0;
					mRemaining = ((data & 1) != 0 ? 128U : 64U) / 2;
				case 3:
					mMode = .SetScaleTable;
					mOffset = 0;
					mRemaining = 64;
				default:
				}

				if (mMode != .Idle)
				{
					// output bits are set in status register regardless of mode
					mOutputMaskBit = (data >> 25) & 1;
					mOutputSigned = ((data >> 26) & 1) != 0;
					mOutputDepth = (data >> 27) & 3;
					mOutput.Flush();
				}
			}
			else if (mMode == .SetQuantTable)
			{
				if (mOffset < 64)
				{
					mLuma[mOffset++ & 63] = (uint8)(data >> 0);
					mLuma[mOffset++ & 63] = (uint8)(data >> 8);
					mLuma[mOffset++ & 63] = (uint8)(data >> 16);
					mLuma[mOffset++ & 63] = (uint8)(data >> 24);
				}
				else
				{
					mChroma[mOffset++ & 63] = (uint8)(data >> 0);
					mChroma[mOffset++ & 63] = (uint8)(data >> 8);
					mChroma[mOffset++ & 63] = (uint8)(data >> 16);
					mChroma[mOffset++ & 63] = (uint8)(data >> 24);
				}
				mRemaining -= 2;
				if (mRemaining == 0) mMode = .Idle;
			}
			else if (mMode == .SetScaleTable)
			{
				mScale[mOffset++ & 63] = (int16)(data >> 0);
				mScale[mOffset++ & 63] = (int16)(data >> 16);
				mRemaining -= 2;
				if (mRemaining == 0) mMode = .Idle;
			}
		}
	}

	public override void WriteWord(uint32 address, uint32 data)
	{
		if (address == 0x1f801820)
		{
			if (mInput.Capacity - mInput.Size < 2) return;
			mInput.Write((uint16)(data >> 0));
			mInput.Write((uint16)(data >> 16));
			ProcessInput();
			return;
		}

		if (address == 0x1f801824)
		{
			if ((data & 0x80000000) != 0) // reset
			{
				mMode = .Idle;
				mOffset = 0;
				mOutputWord = 0;
				mInput.Flush();
				mOutput.Flush();
				mResetPending = true;

				mRemaining = 0;
				mCurrentBlock = 4;
				mOutputMaskBit = 0;
				mOutputSigned = false;
				mOutputDepth = 0;
				mOutputRequest = false;
				mInputRequest = false;
			}
			mOutputRequest = (data & (1U << 29)) != 0;
			mInputRequest = (data & (1U << 30)) != 0;
		}
	}

	bool ReadInputFifo(out uint16 result)
	{
		result = 0;
		if (mResetPending || mRemaining == 0) return false;

		while (mInput.Empty)
		{
			Step(128);
			if (mResetPending || mRemaining == 0) return false;
		}

		Step(1);
		if (mResetPending || mRemaining == 0 || mInput.Empty) return false;
		result = mInput.Read(0);
		--mRemaining;
		return true;
	}

	void WriteOutputFifo(uint32 data)
	{
		while (!mResetPending && !mOutput.Write(data)) Step(128);
	}
}
