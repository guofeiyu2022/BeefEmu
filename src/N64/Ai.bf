// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
// Port of ares/n64/ai (ai.cpp, io.cpp): Audio Interface. The DMA/FIFO logic and interrupts are ported; the
// resulting samples (dac.left / dac.right) are not sent anywhere yet (phase 2: resample dac.frequency -> 44100).
using System;

namespace BeefEmu.N64;

class Ai
{
	N64System mSys;
	public int64 mClock;

	bool mDmaEnable;
	uint32[2] mDmaAddress; // n24
	bool mDmaAddressCarry;
	uint32[2] mDmaLength;  // n18
	uint32 mDmaCount;      // n2
	uint64[2] mDmaOriginPc;
	uint32 mDacRate;       // n14
	uint32 mBitRate;       // n4

	// struct DAC
	public uint32 mFrequency;
	public uint32 mPrecision;
	public uint32 mPeriod;
	public double mLeft, mRight;
	double mDecayFactor;
	public int64 mSamples;

	// Output: DAC samples resampled (linear) from mFrequency to kOutRate into a ring of interleaved stereo floats.
	public const int kOutRate = 44100;
	const int kRingFrames = 16384;
	float[] mRing = new float[kRingFrames * 2] ~ delete _;
	int mRingRead, mRingCount; // in frames
	double mPrevL, mPrevR, mPos;

	public this(N64System sys) { mSys = sys; }

	void Push(float l, float r)
	{
		if (mRingCount == kRingFrames)
		{
			// overflow: drop the oldest frame
			mRingRead = (mRingRead + 1) % kRingFrames;
			mRingCount--;
		}
		int w = (mRingRead + mRingCount) % kRingFrames;
		mRing[w * 2] = l;
		mRing[w * 2 + 1] = r;
		mRingCount++;
	}

	void Resample()
	{
		double step = (double)mFrequency / kOutRate;
		while (mPos < 1.0)
		{
			Push((float)(mPrevL + (mLeft - mPrevL) * mPos), (float)(mPrevR + (mRight - mPrevR) * mPos));
			mPos += step;
		}
		mPos -= 1.0;
		mPrevL = mLeft;
		mPrevR = mRight;
	}

	// Moves up to `capacity` floats (2 per frame) out of the ring.
	public int32 Drain(float* buffer, int32 capacity)
	{
		int frames = Math.Min(mRingCount, capacity / 2);
		for (int i < frames)
		{
			int r = (mRingRead + i) % kRingFrames;
			buffer[i * 2] = mRing[r * 2];
			buffer[i * 2 + 1] = mRing[r * 2 + 1];
		}
		mRingRead = (mRingRead + frames) % kRingFrames;
		mRingCount -= frames;
		return (int32)(frames * 2);
	}

	public void Step(uint32 clocks) { mClock += clocks; }

	public void Power()
	{
		mClock = 0;
		mDmaEnable = false;
		mDmaAddress[0] = mDmaAddress[1] = 0;
		mDmaAddressCarry = false;
		mDmaLength[0] = mDmaLength[1] = 0;
		mDmaCount = 0;
		mDmaOriginPc[0] = mDmaOriginPc[1] = 0;
		mDacRate = 0;
		mBitRate = 0;
		mLeft = 0.0;
		mRight = 0.0;
		mFrequency = 44100;
		mPrecision = 16;
		mPeriod = N64System.Frequency / mFrequency;
		mSamples = 0;
		mRingRead = mRingCount = 0;
		mPrevL = mPrevR = 0.0;
		mPos = 0.0;
		UpdateDecay();
	}

	void UpdateDecay()
	{
		mDecayFactor = Math.Exp(-1.0 / (mFrequency * 0.003));
	}

	public void Main()
	{
		while (mClock < 0)
		{
			Sample();
			Resample();
			mSamples++;
			Step(mPeriod);
		}
	}

	void Sample()
	{
		bool active = false;

		if (mDmaCount != 0 && mDmaLength[0] != 0 && mDmaEnable)
		{
			// dmaAddress[0].bit(13,23) += dmaAddressCarry
			uint32 upper = (((mDmaAddress[0] >> 13) + (mDmaAddressCarry ? 1U : 0U)) & 0x7ff) << 13;
			mDmaAddress[0] = upper | (mDmaAddress[0] & 0x1fff);
			uint32 data = (uint32)mSys.mRdram.Read(Sz.Word, mDmaAddress[0], .AI_DMA);
			mLeft = (int16)(data >> 16) / 32768.0;
			mRight = (int16)(data >> 0) / 32768.0;

			// dmaAddress[0].bit(0,12) += 4
			uint32 low = (mDmaAddress[0] + 4) & 0x1fff;
			mDmaAddress[0] = (mDmaAddress[0] & ~0x1fffU) | low;
			mDmaAddressCarry = low == 0;
			mDmaLength[0] = (mDmaLength[0] - 4) & 0x3'ffff;
			active = true;
		}

		if (mDmaCount != 0 && mDmaLength[0] == 0)
		{
			mDmaCount = (mDmaCount - 1) & 3;
			if (mDmaCount != 0)
			{
				mDmaAddress[0] = mDmaAddress[1];
				mDmaLength[0] = mDmaLength[1];
				mDmaOriginPc[0] = mDmaOriginPc[1];
				mSys.mMi.Raise(.AI);
			}
		}

		if (!active)
		{
			mLeft *= mDecayFactor;
			mRight *= mDecayFactor;
			if (Math.Abs(mLeft) < 1e-7) mLeft = 0.0;
			if (Math.Abs(mRight) < 1e-7) mRight = 0.0;
		}
	}

	// io.cpp
	public uint32 ReadWord(uint32 addressIn)
	{
		let address = (addressIn & 0x1f) >> 2;
		uint32 data = 0;

		if (address != 3)
		{
			// AI_LENGTH (mirrored)
			data = mDmaLength[0] & 0x3'ffff;
		}

		if (address == 3)
		{
			// AI_STATUS
			if (mDmaCount > 1) data |= 1 << 0;
			data |= 1 << 20;
			data |= 1 << 24;
			if (mDmaEnable) data |= 1 << 25;
			if (mDmaCount > 0) data |= 1 << 30;
			if (mDmaCount > 1) data |= 1U << 31;
			mSys.mCpu.ForceSynchronize();
		}
		return data;
	}

	public void WriteWord(uint32 addressIn, uint32 data)
	{
		let address = (addressIn & 0x1f) >> 2;

		if (address == 0)
		{
			// AI_DRAM_ADDRESS
			if (mDmaCount < 2)
			{
				mDmaAddress[mDmaCount] = (data & 0xff'ffff) & ~7U;
			}
		}

		if (address == 1)
		{
			// AI_LENGTH
			uint32 length = (data & 0x3'ffff) & ~7U;
			if (mDmaCount < 2)
			{
				if (mDmaCount == 0) mSys.mMi.Raise(.AI);
				mDmaLength[mDmaCount] = length;
				mDmaOriginPc[mDmaCount] = mSys.mCpu.Pc;
				mDmaCount++;
			}
		}

		if (address == 2)
		{
			// AI_CONTROL
			mDmaEnable = (data & 1) != 0;
		}

		if (address == 3)
		{
			// AI_STATUS
			mSys.mMi.Lower(.AI);
		}

		if (address == 4)
		{
			// AI_DACRATE
			let frequency = mFrequency;
			mDacRate = data & 0x3fff;
			mFrequency = (uint32)Math.Max(1U, mSys.VideoFrequency / (mDacRate + 1));
			mPeriod = N64System.Frequency / mFrequency;
			if (frequency != mFrequency)
			{
				UpdateDecay();
			}
		}

		if (address == 5)
		{
			// AI_BITRATE
			mBitRate = data & 0xf;
			mPrecision = mBitRate + 1;
		}
	}
}
