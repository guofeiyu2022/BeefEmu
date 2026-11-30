// Ported from ares (ISC license), ares/gba/apu/*.cpp
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
//
// Output is produced at 262144 Hz stereo and written into a preallocated ring buffer (the APU runs inside a
// fiber, so it must not allocate), then resampled to the host rate with a 20 Hz high-pass like ares' stream.
using System;

namespace BeefEmu.GBA;

class ApuEnvelope
{
	public uint32 frequency; // n3
	public uint32 direction; // n1
	public uint32 volume;    // n4
	public uint32 period;    // n3
	public bool DacEnable => volume != 0 || direction != 0;

	public void Reset() { frequency = 0; direction = 0; volume = 0; period = 0; }
}

class ApuFifo
{
	public uint32 mBuffer;
	public uint32[8] mSamples;
	public int32 mActive;     // i8
	public int32 mOutput;     // i8
	public uint32 mRdoffset;  // n3
	public uint32 mWroffset;  // n3
	public uint32 mSamplesRead; // n3
	public uint32 mVolume;    // 0 = 50%, 1 = 100%
	public bool mLenable;
	public bool mRenable;
	public uint32 mTimer;     // n1

	public uint32 Size => (mWroffset - mRdoffset) & 7;

	public void Sample() { mOutput = mActive; }

	public void Read()
	{
		if (mSamplesRead < 4)
		{
			mActive = (int32)(int8)(uint8)(mBuffer >> (int)(8 * mSamplesRead));
			mSamplesRead = (mSamplesRead + 1) & 7;
		}
		if (Size > 0)
		{
			if (mSamplesRead >= 4)
			{
				mSamplesRead = 0;
				mBuffer = mSamples[mRdoffset];
				mRdoffset = (mRdoffset + 1) & 7;
			}
		}
	}

	public void Write(uint32 address, uint8 b)
	{
		int shift = (int)((address & 3) * 8);
		mSamples[mWroffset] = (mSamples[mWroffset] & ~(0xffU << shift)) | ((uint32)b << shift);
		if ((address & 3) == 3) mWroffset = (mWroffset + 1) & 7;
	}

	public void Reset()
	{
		mBuffer = 0;
		for (int i < 8) mSamples[i] = 0;
		mActive = 0; mOutput = 0; mRdoffset = 0; mWroffset = 0; mSamplesRead = 0;
	}

	public void Power()
	{
		Reset();
		mVolume = 0; mLenable = false; mRenable = false; mTimer = 0;
	}
}

class Apu : IThreadMain, IIo
{
	public const int kOutRate = 48000;
	const int RingSize = 1 << 17; // floats (L,R interleaved)

	Gba mGba;
	public Thread mThread;
	uint32 mClock;

	// bias
	uint32 mBiasLevel = 0x200; // n10
	uint32 mBiasAmplitude;     // n2

	// ---- Square 1 / 2 ----
	class Square
	{
		public ApuEnvelope envelope = new .() ~ delete _;
		public bool enable;
		public uint32 length;     // n6
		public uint32 duty;       // n2
		public uint32 frequency;  // n11
		public bool counter;
		public bool initialize;
		public int32 shadowfrequency;
		public bool signal;
		public uint32 output;     // n4
		public uint32 period;     // n32
		public uint32 phase;      // n3
		public uint32 volume;     // n4

		// Square1 only
		public uint32 sweepShift;     // n3
		public uint32 sweepDirection; // n1
		public uint32 sweepFrequency; // n3
		public bool sweepEnable;
		public bool sweepNegate;
		public uint32 sweepPeriod;    // n3

		public void Run()
		{
			if (period != 0)
			{
				period--;
				if (period == 0)
				{
					period = 2 * (2048 - frequency);
					phase = (phase + 1) & 7;
					switch (duty)
					{
					case 0: signal = phase == 6; // _____-_
					case 1: signal = phase >= 6; // ______--
					case 2: signal = phase >= 4; // ____----
					default: signal = phase <= 5; // ------__
					}
				}
			}
			uint32 sample = volume;
			if (!enable || !signal) sample = 0;
			output = sample;
		}

		public void ClockLength()
		{
			if (enable && counter)
			{
				length = (length + 1) & 63;
				if (length == 0) enable = false;
			}
		}

		public void ClockEnvelope()
		{
			if (enable && envelope.frequency != 0)
			{
				envelope.period = (envelope.period - 1) & 7;
				if (envelope.period == 0)
				{
					envelope.period = envelope.frequency;
					if (envelope.direction == 0 && volume > 0) volume--;
					if (envelope.direction == 1 && volume < 15) volume++;
				}
			}
		}

		public void RunSweep(bool update)
		{
			if (!sweepEnable) return;
			sweepNegate = sweepDirection != 0;
			int32 delta = shadowfrequency >> (int)sweepShift;
			int32 updatefrequency = shadowfrequency + (sweepNegate ? -delta : delta);
			if (updatefrequency > 2047)
			{
				enable = false;
			}
			else if (sweepShift != 0 && update)
			{
				shadowfrequency = updatefrequency;
				frequency = (uint32)updatefrequency & 0x7ff;
				period = 2 * (2048 - frequency);
			}
		}

		public void ClockSweep()
		{
			if (enable && sweepFrequency != 0)
			{
				sweepPeriod = (sweepPeriod - 1) & 7;
				if (sweepPeriod == 0)
				{
					sweepPeriod = sweepFrequency;
					RunSweep(true);
					RunSweep(false);
				}
			}
		}

		public void Power()
		{
			envelope.Reset();
			sweepShift = 0; sweepDirection = 0; sweepFrequency = 0; sweepEnable = false; sweepNegate = false; sweepPeriod = 0;
			enable = false; length = 0; duty = 0; frequency = 0; counter = false; initialize = false;
			shadowfrequency = 0; signal = false; output = 0; period = 0; phase = 0; volume = 0;
		}
	}

	Square mSquare1 = new .() ~ delete _;
	Square mSquare2 = new .() ~ delete _;

	// ---- Wave ----
	bool mWaveMode, mWaveBank, mWaveDacEnable;
	uint32 mWaveLength;      // n8
	uint32 mWaveVolume;      // n3
	uint32 mWaveFrequency;   // n11
	bool mWaveCounter, mWaveInitialize;
	uint8[64] mWavePattern;  // n4 x 2 banks of 32
	bool mWaveEnable;
	uint32 mWaveOutput;      // n4
	uint32 mWavePatternAddr; // n5
	uint32 mWavePatternBank; // n1
	uint32 mWavePatternSample; // n4
	uint32 mWavePeriod;

	// ---- Noise ----
	ApuEnvelope mNoiseEnvelope = new .() ~ delete _;
	uint32 mNoiseLength;     // n6
	uint32 mNoiseDivisor;    // n3
	bool mNoiseNarrow;
	uint32 mNoiseFrequency;  // n4
	bool mNoiseCounter, mNoiseInitialize, mNoiseEnable;
	uint32 mNoiseLfsr;       // n15
	uint32 mNoiseOutput;     // n4
	uint32 mNoisePeriod;
	uint32 mNoiseVolume;     // n4

	// ---- Sequencer ----
	uint32 mSeqVolume;       // n2
	uint32 mSeqLvolume, mSeqRvolume; // n3
	bool[4] mSeqLenable;
	bool[4] mSeqRenable;
	bool mSeqMasterEnable;
	uint32 mSeqBase;         // n12
	uint32 mSeqStep;         // n3
	int32 mSeqLoutput, mSeqRoutput; // n10

	public ApuFifo[2] mFifo;

	// ---- output ring buffer and resampler ----
	float[] mRing = new float[RingSize] ~ delete _;
	int mRingHead;
	int mRingTail;
	double mAccL, mAccR;
	int32 mAccCount;
	double mPhase;
	double mHpA;
	double mHpPrevInL, mHpPrevOutL, mHpPrevInR, mHpPrevOutR;

	public this(Gba gba)
	{
		mGba = gba;
		mThread = new Thread(gba.mSched, this);
		mFifo[0] = new ApuFifo();
		mFifo[1] = new ApuFifo();
		mHpA = Math.Exp(-2.0 * Math.PI_d * 20.0 / 262144.0);
	}

	public ~this()
	{
		delete mThread;
		delete mFifo[0];
		delete mFifo[1];
	}

	public void Power(Bus bus)
	{
		mThread.Create(Gba.Frequency);
		mClock = 0;
		mBiasLevel = 0x200;
		mBiasAmplitude = 0;
		mSquare1.Power();
		mSquare2.Power();
		WavePower();
		NoisePower();
		SequencerPower();
		mFifo[0].Power();
		mFifo[1].Power();
		mRingHead = 0; mRingTail = 0;
		mAccL = 0; mAccR = 0; mAccCount = 0; mPhase = 0;
		mHpPrevInL = 0; mHpPrevOutL = 0; mHpPrevInR = 0; mHpPrevOutR = 0;
		for (uint32 n = 0x060; n <= 0x0a7; n++) bus.mIo[n] = this;
	}

	// ---- host side ----

	// Copies up to maxFloats interleaved stereo samples into dst; returns the number of floats copied.
	public int Drain(float* dst, int maxFloats)
	{
		int n = 0;
		while (n < maxFloats && mRingTail != mRingHead)
		{
			dst[n++] = mRing[mRingTail];
			mRingTail = (mRingTail + 1) & (RingSize - 1);
		}
		return n;
	}

	public int Available => (mRingHead - mRingTail) & (RingSize - 1);

	void Frame(double l, double r)
	{
		// 20 Hz first-order high-pass at the 262144 Hz source rate
		double outL = mHpA * (mHpPrevOutL + l - mHpPrevInL);
		mHpPrevInL = l; mHpPrevOutL = outL;
		double outR = mHpA * (mHpPrevOutR + r - mHpPrevInR);
		mHpPrevInR = r; mHpPrevOutR = outR;

		mAccL += outL; mAccR += outR; mAccCount++;
		mPhase += kOutRate;
		if (mPhase >= 262144.0)
		{
			mPhase -= 262144.0;
			float fl = (float)(mAccL / mAccCount);
			float fr = (float)(mAccR / mAccCount);
			mAccL = 0; mAccR = 0; mAccCount = 0;

			int next = (mRingHead + 2) & (RingSize - 1);
			if (next != mRingTail) // drop samples if the host is not draining
			{
				mRing[mRingHead] = fl;
				mRing[(mRingHead + 1) & (RingSize - 1)] = fr;
				mRingHead = next;
			}
		}
	}

	// ---- apu.cpp ---------------------------------------------------------------------------

	public void Main()
	{
		// GBA clock runs at 16777216hz; GBA PSG channels run at 2097152hz
		Sequence();
		Step(8);

		// audio PWM output frequency and bit-rate are dependent upon amplitude setting; always run at the maximum 262144hz
		mClock++;
		if ((mClock & 7) != 0) return;

		int32 lsample = (int32)mBiasLevel - 0x0200;
		int32 rsample = (int32)mBiasLevel - 0x0200;

		// (ares' comment says amplitude 0 = 32768hz .. 3 = 262144hz; the mask below is what the code does)
		if ((mClock & (63U >> (int)(3 - mBiasAmplitude))) == 0)
		{
			SequencerSample();
			mFifo[0].Sample();
			mFifo[1].Sample();
		}

		lsample += mSeqLoutput;
		rsample += mSeqRoutput;

		int32 fifo0 = mFifo[0].mOutput << (int)mFifo[0].mVolume;
		int32 fifo1 = mFifo[1].mOutput << (int)mFifo[1].mVolume;
		if (mFifo[0].mLenable) lsample += fifo0;
		if (mFifo[1].mLenable) lsample += fifo1;
		if (mFifo[0].mRenable) rsample += fifo0;
		if (mFifo[1].mRenable) rsample += fifo1;

		lsample = Math.Clamp(lsample, -1024, 1023); // sclamp<11>
		rsample = Math.Clamp(rsample, -1024, 1023);

		// clip 11-bit signed output to more limited output bit-rate
		if (mBiasAmplitude == 1) { lsample &= ~1; rsample &= ~1; } // 8-bit
		if (mBiasAmplitude == 2) { lsample &= ~3; rsample &= ~3; } // 7-bit
		if (mBiasAmplitude == 3) { lsample &= ~7; rsample &= ~7; } // 6-bit

		if (mGba.mCpu.Stopped) { lsample = 0; rsample = 0; }

		Frame((double)(lsample << 5) / 32768.0, (double)(rsample << 5) / 32768.0);
	}

	void Step(uint32 clocks)
	{
		mThread.Step(clocks);
		mThread.Synchronize(mGba.mCpu.mThread);
	}

	// ---- sequencer.cpp ---------------------------------------------------------------------

	void Sequence()
	{
		if (mSeqBase == 0) // 512hz
		{
			if (mSeqStep == 0 || mSeqStep == 2 || mSeqStep == 4 || mSeqStep == 6) // 256hz
			{
				mSquare1.ClockLength();
				mSquare2.ClockLength();
				WaveClockLength();
				NoiseClockLength();
			}
			if (mSeqStep == 2 || mSeqStep == 6) // 128hz
			{
				mSquare1.ClockSweep();
			}
			if (mSeqStep == 7) // 64hz
			{
				mSquare1.ClockEnvelope();
				mSquare2.ClockEnvelope();
				NoiseClockEnvelope();
			}
			mSeqStep = (mSeqStep + 1) & 7;
		}
		mSeqBase = (mSeqBase + 1) & 0xfff;

		if (mSquare1.enable) mSquare1.Run();
		if (mSquare2.enable) mSquare2.Run();
		if (mWaveEnable) WaveRun();
		if (mNoiseEnable) NoiseRun();
	}

	void SequencerSample()
	{
		mSeqLoutput = 0;
		mSeqRoutput = 0;
		if (!mSeqMasterEnable) return;

		if (mSeqLenable[0]) mSeqLoutput += (int32)mSquare1.output;
		if (mSeqLenable[1]) mSeqLoutput += (int32)mSquare2.output;
		if (mSeqLenable[2]) mSeqLoutput += (int32)mWaveOutput;
		if (mSeqLenable[3]) mSeqLoutput += (int32)mNoiseOutput;
		mSeqLoutput *= (int32)(1 + mSeqLvolume);
		mSeqLoutput <<= 1;
		mSeqLoutput >>= (int)(3 - mSeqVolume);
		mSeqLoutput &= 0x3ff;

		if (mSeqRenable[0]) mSeqRoutput += (int32)mSquare1.output;
		if (mSeqRenable[1]) mSeqRoutput += (int32)mSquare2.output;
		if (mSeqRenable[2]) mSeqRoutput += (int32)mWaveOutput;
		if (mSeqRenable[3]) mSeqRoutput += (int32)mNoiseOutput;
		mSeqRoutput *= (int32)(1 + mSeqRvolume);
		mSeqRoutput <<= 1;
		mSeqRoutput >>= (int)(3 - mSeqVolume);
		mSeqRoutput &= 0x3ff;
	}

	static uint32 B(bool v, int shift) => v ? (1U << shift) : 0U;

	uint8 SequencerRead(uint32 address)
	{
		switch (address)
		{
		case 0: return (uint8)((mSeqRvolume << 0) | (mSeqLvolume << 4));
		case 1:
			return (uint8)(B(mSeqRenable[0], 0) | B(mSeqRenable[1], 1) | B(mSeqRenable[2], 2) | B(mSeqRenable[3], 3)
				| B(mSeqLenable[0], 4) | B(mSeqLenable[1], 5) | B(mSeqLenable[2], 6) | B(mSeqLenable[3], 7));
		case 2:
			return (uint8)(B(mSquare1.enable, 0) | B(mSquare2.enable, 1) | B(mWaveEnable, 2) | B(mNoiseEnable, 3) | B(mSeqMasterEnable, 7));
		}
		return 0;
	}

	void SequencerWrite(uint32 address, uint8 b)
	{
		switch (address)
		{
		case 0: // NR50
			mSeqRvolume = (uint32)(b & 7);
			mSeqLvolume = (uint32)((b >> 4) & 7);
		case 1: // NR51
			mSeqRenable[0] = (b & 1) != 0;
			mSeqRenable[1] = ((b >> 1) & 1) != 0;
			mSeqRenable[2] = ((b >> 2) & 1) != 0;
			mSeqRenable[3] = ((b >> 3) & 1) != 0;
			mSeqLenable[0] = ((b >> 4) & 1) != 0;
			mSeqLenable[1] = ((b >> 5) & 1) != 0;
			mSeqLenable[2] = ((b >> 6) & 1) != 0;
			mSeqLenable[3] = ((b >> 7) & 1) != 0;
		case 2: // NR52
			mSeqMasterEnable = ((b >> 7) & 1) != 0;
		}
	}

	void SequencerPower()
	{
		mSeqVolume = 0; mSeqLvolume = 0; mSeqRvolume = 0;
		for (int i < 4) { mSeqLenable[i] = false; mSeqRenable[i] = false; }
		mSeqMasterEnable = false;
		mSeqBase = 0; mSeqStep = 0;
		mSeqLoutput = 0; mSeqRoutput = 0;
	}

	// ---- square1.cpp / square2.cpp ---------------------------------------------------------

	uint8 SquareRead(Square s, uint32 address, bool isSquare1)
	{
		switch (address)
		{
		case 0: return isSquare1 ? (uint8)((s.sweepShift << 0) | (s.sweepDirection << 3) | (s.sweepFrequency << 4)) : (uint8)0;
		case 1: return (uint8)(s.duty << 6);
		case 2: return (uint8)((s.envelope.frequency << 0) | (s.envelope.direction << 3) | (s.envelope.volume << 4));
		case 3: return 0;
		case 4: return (uint8)(B(s.counter, 6));
		}
		return 0;
	}

	void SquareWrite(Square s, uint32 address, uint8 b, bool isSquare1)
	{
		switch (address)
		{
		case 0: // NR10 (square 1 only)
			if (!isSquare1) return;
			if (s.sweepNegate && s.sweepDirection != 0 && (b & 0x08) == 0) s.enable = false;
			s.sweepShift = (uint32)(b & 7);
			s.sweepDirection = (uint32)((b >> 3) & 1);
			s.sweepFrequency = (uint32)((b >> 4) & 7);
		case 1: // NR11 / NR21
			s.length = (uint32)(b & 63);
			s.duty = (uint32)((b >> 6) & 3);
		case 2: // NR12 / NR22
			s.envelope.frequency = (uint32)(b & 7);
			s.envelope.direction = (uint32)((b >> 3) & 1);
			s.envelope.volume = (uint32)((b >> 4) & 15);
			if (!s.envelope.DacEnable) s.enable = false;
		case 3: // NR13 / NR23
			s.frequency = (s.frequency & 0xff00) | b;
		case 4: // NR14 / NR24
			s.frequency = (s.frequency & 0x00ff) | ((uint32)b << 8);
			s.frequency &= 0x7ff;
			s.counter = ((b >> 6) & 1) != 0;
			s.initialize = ((b >> 7) & 1) != 0;
			if (s.initialize)
			{
				s.enable = s.envelope.DacEnable;
				s.period = 2 * (2048 - s.frequency);
				s.envelope.period = s.envelope.frequency;
				s.volume = s.envelope.volume;
				if (isSquare1)
				{
					s.shadowfrequency = (int32)s.frequency;
					s.sweepPeriod = s.sweepFrequency;
					s.sweepEnable = s.sweepPeriod != 0 || s.sweepShift != 0;
					s.sweepNegate = false;
					if (s.sweepShift != 0) s.RunSweep(false);
				}
			}
		}
	}

	// ---- wave.cpp --------------------------------------------------------------------------

	static readonly uint32[8] sWaveMultiplier = .(0, 4, 2, 1, 3, 3, 3, 3);

	void WaveRun()
	{
		if (mWavePeriod != 0)
		{
			mWavePeriod--;
			if (mWavePeriod == 0)
			{
				mWavePeriod = 1 * (2048 - mWaveFrequency);
				mWavePatternSample = mWavePattern[(mWavePatternBank << 5) | mWavePatternAddr];
				mWavePatternAddr = (mWavePatternAddr + 1) & 31;
				if (mWavePatternAddr == 0) mWavePatternBank ^= mWaveMode ? 1U : 0U;
			}
		}
		mWaveOutput = mWavePatternSample;
		mWaveOutput = (mWaveOutput * sWaveMultiplier[mWaveVolume]) / 4;
		if (!mWaveEnable) mWaveOutput = 0;
	}

	void WaveClockLength()
	{
		if (mWaveEnable && mWaveCounter)
		{
			mWaveLength = (mWaveLength + 1) & 255;
			if (mWaveLength == 0) mWaveEnable = false;
		}
	}

	uint8 WaveRead(uint32 address)
	{
		switch (address)
		{
		case 0: return (uint8)(B(mWaveMode, 5) | B(mWaveBank, 6) | B(mWaveDacEnable, 7));
		case 1: return 0;
		case 2: return (uint8)(mWaveVolume << 5);
		case 3: return 0;
		case 4: return (uint8)B(mWaveCounter, 6);
		}
		return 0;
	}

	void WaveWrite(uint32 address, uint8 b)
	{
		switch (address)
		{
		case 0: // NR30
			mWaveMode = ((b >> 5) & 1) != 0;
			mWaveBank = ((b >> 6) & 1) != 0;
			mWaveDacEnable = ((b >> 7) & 1) != 0;
			if (!mWaveDacEnable) mWaveEnable = false;
		case 1: // NR31
			mWaveLength = b;
		case 2: // NR32
			mWaveVolume = (uint32)((b >> 5) & 7);
		case 3: // NR33
			mWaveFrequency = (mWaveFrequency & 0xff00) | b;
		case 4: // NR34
			mWaveFrequency = ((mWaveFrequency & 0x00ff) | ((uint32)b << 8)) & 0x7ff;
			mWaveCounter = ((b >> 6) & 1) != 0;
			mWaveInitialize = ((b >> 7) & 1) != 0;
			if (mWaveInitialize)
			{
				mWaveEnable = mWaveDacEnable;
				mWavePeriod = 1 * (2048 - mWaveFrequency);
				mWavePatternAddr = 0;
				mWavePatternBank = mWaveMode ? 0U : (mWaveBank ? 1U : 0U);
			}
		}
	}

	uint32 WaveFreeBank => !(mWaveBank && mSeqMasterEnable) ? 1U : 0U;

	uint8 WaveReadRAM(uint32 address)
	{
		uint32 b = 0;
		b |= (uint32)mWavePattern[(WaveFreeBank << 5) | (address << 1) | 0] << 4;
		b |= (uint32)mWavePattern[(WaveFreeBank << 5) | (address << 1) | 1] << 0;
		return (uint8)b;
	}

	void WaveWriteRAM(uint32 address, uint8 b)
	{
		mWavePattern[(WaveFreeBank << 5) | (address << 1) | 0] = (uint8)(b >> 4);
		mWavePattern[(WaveFreeBank << 5) | (address << 1) | 1] = (uint8)(b & 15);
	}

	void WavePower()
	{
		mWaveMode = false; mWaveBank = false; mWaveDacEnable = false; mWaveLength = 0; mWaveVolume = 0;
		mWaveFrequency = 0; mWaveCounter = false; mWaveInitialize = false;
		for (int i < 64) mWavePattern[i] = 0;
		mWaveEnable = false; mWaveOutput = 0; mWavePatternAddr = 0; mWavePatternBank = 0; mWavePatternSample = 0; mWavePeriod = 0;
	}

	// ---- noise.cpp -------------------------------------------------------------------------

	uint32 NoiseDivider => mNoiseDivisor == 0 ? 4U : mNoiseDivisor * 8;

	void NoiseRun()
	{
		if (mNoisePeriod != 0)
		{
			mNoisePeriod--;
			if (mNoisePeriod == 0)
			{
				mNoisePeriod = NoiseDivider << (int)mNoiseFrequency;
				if (mNoiseFrequency < 14)
				{
					uint32 bit = (mNoiseLfsr ^ (mNoiseLfsr >> 1)) & 1;
					mNoiseLfsr = ((mNoiseLfsr >> 1) ^ (bit << (mNoiseNarrow ? 6 : 14))) & 0x7fff;
				}
			}
		}
		mNoiseOutput = mNoiseVolume;
		if (!mNoiseEnable || (mNoiseLfsr & 1) != 0) mNoiseOutput = 0;
	}

	void NoiseClockLength()
	{
		if (mNoiseEnable && mNoiseCounter)
		{
			mNoiseLength = (mNoiseLength + 1) & 63;
			if (mNoiseLength == 0) mNoiseEnable = false;
		}
	}

	void NoiseClockEnvelope()
	{
		if (mNoiseEnable && mNoiseEnvelope.frequency != 0)
		{
			mNoiseEnvelope.period = (mNoiseEnvelope.period - 1) & 7;
			if (mNoiseEnvelope.period == 0)
			{
				mNoiseEnvelope.period = mNoiseEnvelope.frequency;
				if (mNoiseEnvelope.direction == 0 && mNoiseVolume > 0) mNoiseVolume--;
				if (mNoiseEnvelope.direction == 1 && mNoiseVolume < 15) mNoiseVolume++;
			}
		}
	}

	uint8 NoiseRead(uint32 address)
	{
		switch (address)
		{
		case 1: return 0;
		case 2: return (uint8)((mNoiseEnvelope.frequency << 0) | (mNoiseEnvelope.direction << 3) | (mNoiseEnvelope.volume << 4));
		case 3: return (uint8)((mNoiseDivisor << 0) | B(mNoiseNarrow, 3) | (mNoiseFrequency << 4));
		case 4: return (uint8)B(mNoiseCounter, 6);
		}
		return 0;
	}

	void NoiseWrite(uint32 address, uint8 b)
	{
		switch (address)
		{
		case 1: // NR41
			mNoiseLength = (uint32)(b & 63);
		case 2: // NR42
			mNoiseEnvelope.frequency = (uint32)(b & 7);
			mNoiseEnvelope.direction = (uint32)((b >> 3) & 1);
			mNoiseEnvelope.volume = (uint32)((b >> 4) & 15);
			if (!mNoiseEnvelope.DacEnable) mNoiseEnable = false;
		case 3: // NR43
			mNoiseDivisor = (uint32)(b & 7);
			mNoiseNarrow = ((b >> 3) & 1) != 0;
			mNoiseFrequency = (uint32)((b >> 4) & 15);
			mNoisePeriod = NoiseDivider << (int)mNoiseFrequency;
		case 4: // NR44
			mNoiseCounter = ((b >> 6) & 1) != 0;
			mNoiseInitialize = ((b >> 7) & 1) != 0;
			if (mNoiseInitialize)
			{
				mNoiseEnable = mNoiseEnvelope.DacEnable;
				mNoiseLfsr = 0x7fff;
				mNoiseEnvelope.period = mNoiseEnvelope.frequency;
				mNoiseVolume = mNoiseEnvelope.volume;
			}
		}
	}

	void NoisePower()
	{
		mNoiseEnvelope.Reset();
		mNoiseLength = 0; mNoiseDivisor = 0; mNoiseNarrow = false; mNoiseFrequency = 0;
		mNoiseCounter = false; mNoiseInitialize = false; mNoiseEnable = false;
		mNoiseLfsr = 0; mNoiseOutput = 0; mNoisePeriod = 0; mNoiseVolume = 0;
	}

	// ---- io.cpp ----------------------------------------------------------------------------

	public uint8 ReadIO(uint32 address)
	{
		mGba.mCpu.mThread.Synchronize(mThread);
		switch (address)
		{
		case 0x0400'0060: return SquareRead(mSquare1, 0, true);   // NR10
		case 0x0400'0061: return 0x00;
		case 0x0400'0062: return SquareRead(mSquare1, 1, true);   // NR11
		case 0x0400'0063: return SquareRead(mSquare1, 2, true);   // NR12
		case 0x0400'0064: return SquareRead(mSquare1, 3, true);   // NR13
		case 0x0400'0065: return SquareRead(mSquare1, 4, true);   // NR14
		case 0x0400'0066: return 0x00;
		case 0x0400'0067: return 0x00;
		case 0x0400'0068: return SquareRead(mSquare2, 1, false);  // NR21
		case 0x0400'0069: return SquareRead(mSquare2, 2, false);  // NR22
		case 0x0400'006a: return 0x00;
		case 0x0400'006b: return 0x00;
		case 0x0400'006c: return SquareRead(mSquare2, 3, false);  // NR23
		case 0x0400'006d: return SquareRead(mSquare2, 4, false);  // NR24
		case 0x0400'006e: return 0x00;
		case 0x0400'006f: return 0x00;
		case 0x0400'0070: return WaveRead(0);                     // NR30
		case 0x0400'0071: return 0x00;
		case 0x0400'0072: return WaveRead(1);                     // NR31
		case 0x0400'0073: return WaveRead(2);                     // NR32
		case 0x0400'0074: return WaveRead(3);                     // NR33
		case 0x0400'0075: return WaveRead(4);                     // NR34
		case 0x0400'0076: return 0x00;
		case 0x0400'0077: return 0x00;
		case 0x0400'0078: return NoiseRead(1);                    // NR41
		case 0x0400'0079: return NoiseRead(2);                    // NR42
		case 0x0400'007a: return 0x00;
		case 0x0400'007b: return 0x00;
		case 0x0400'007c: return NoiseRead(3);                    // NR43
		case 0x0400'007d: return NoiseRead(4);                    // NR44
		case 0x0400'007e: return 0x00;
		case 0x0400'007f: return 0x00;
		case 0x0400'0080: return SequencerRead(0);                // NR50
		case 0x0400'0081: return SequencerRead(1);                // NR51
		case 0x0400'0082: return (uint8)((mSeqVolume << 0) | (mFifo[0].mVolume << 2) | (mFifo[1].mVolume << 3)); // SOUND_CNT_H
		case 0x0400'0083:
			return (uint8)(B(mFifo[0].mRenable, 0) | B(mFifo[0].mLenable, 1) | (mFifo[0].mTimer << 2)
				| B(mFifo[1].mRenable, 4) | B(mFifo[1].mLenable, 5) | (mFifo[1].mTimer << 6));
		case 0x0400'0084: return SequencerRead(2);                // NR52
		case 0x0400'0085: return 0x00;
		case 0x0400'0086: return 0x00;
		case 0x0400'0087: return 0x00;
		case 0x0400'0088: return (uint8)(mBiasLevel & 0xff);      // SOUNDBIAS
		case 0x0400'0089: return (uint8)(((mBiasLevel >> 8) & 3) | (mBiasAmplitude << 6));
		case 0x0400'008a: return 0x00;
		case 0x0400'008b: return 0x00;
		}
		if (address >= 0x0400'0090 && address <= 0x0400'009f) return WaveReadRAM(address - 0x0400'0090);
		return (uint8)(mGba.mCpu.mMdr >> (int)(8 * (address & 3)));
	}

	public void WriteIO(uint32 address, uint8 data)
	{
		if (!mSeqMasterEnable && (address < 0x0400'0080 || address >= 0x0400'00a0)) return;
		mGba.mCpu.mThread.Synchronize(mThread);
		switch (address)
		{
		case 0x0400'0060: SquareWrite(mSquare1, 0, data, true);
		case 0x0400'0061: return;
		case 0x0400'0062: SquareWrite(mSquare1, 1, data, true);
		case 0x0400'0063: SquareWrite(mSquare1, 2, data, true);
		case 0x0400'0064: SquareWrite(mSquare1, 3, data, true);
		case 0x0400'0065: SquareWrite(mSquare1, 4, data, true);
		case 0x0400'0068: SquareWrite(mSquare2, 1, data, false);
		case 0x0400'0069: SquareWrite(mSquare2, 2, data, false);
		case 0x0400'006c: SquareWrite(mSquare2, 3, data, false);
		case 0x0400'006d: SquareWrite(mSquare2, 4, data, false);
		case 0x0400'0070: WaveWrite(0, data);
		case 0x0400'0071: return;
		case 0x0400'0072: WaveWrite(1, data);
		case 0x0400'0073: WaveWrite(2, data);
		case 0x0400'0074: WaveWrite(3, data);
		case 0x0400'0075: WaveWrite(4, data);
		case 0x0400'0078: NoiseWrite(1, data);
		case 0x0400'0079: NoiseWrite(2, data);
		case 0x0400'007c: NoiseWrite(3, data);
		case 0x0400'007d: NoiseWrite(4, data);
		case 0x0400'0080: SequencerWrite(0, data);
		case 0x0400'0081: SequencerWrite(1, data);
		case 0x0400'0082:
			mSeqVolume = (uint32)(data & 3);
			mFifo[0].mVolume = (uint32)((data >> 2) & 1);
			mFifo[1].mVolume = (uint32)((data >> 3) & 1);
		case 0x0400'0083:
			mFifo[0].mRenable = (data & 1) != 0;
			mFifo[0].mLenable = ((data >> 1) & 1) != 0;
			mFifo[0].mTimer = (uint32)((data >> 2) & 1);
			if (((data >> 3) & 1) != 0) mFifo[0].Reset();
			mFifo[1].mRenable = ((data >> 4) & 1) != 0;
			mFifo[1].mLenable = ((data >> 5) & 1) != 0;
			mFifo[1].mTimer = (uint32)((data >> 6) & 1);
			if (((data >> 7) & 1) != 0) mFifo[1].Reset();
		case 0x0400'0084: SequencerWrite(2, data);
		case 0x0400'0085: return;
		case 0x0400'0088: mBiasLevel = (mBiasLevel & 0x300) | data;
		case 0x0400'0089:
			mBiasLevel = (mBiasLevel & 0x0ff) | ((uint32)(data & 3) << 8);
			mBiasAmplitude = (uint32)((data >> 6) & 3);
		case 0x0400'00a0, 0x0400'00a1, 0x0400'00a2, 0x0400'00a3: mFifo[0].Write(address, data);
		case 0x0400'00a4, 0x0400'00a5, 0x0400'00a6, 0x0400'00a7: mFifo[1].Write(address, data);
		default:
			if (address >= 0x0400'0090 && address <= 0x0400'009f) WaveWriteRAM(address - 0x0400'0090, data);
		}
	}
}
