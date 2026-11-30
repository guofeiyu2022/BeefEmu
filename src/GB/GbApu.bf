// Ported from ares (ISC license), ares/gb/apu/*
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
//
// The APU runs at 2 MiHz (one Tick() per APU clock = every second CPU T-cycle at normal speed). ares feeds each
// of those samples to its audio stream (resampler + 20 Hz high-pass); here they are box-averaged down to the
// output rate (48 kHz) and high-passed with the same one-pole filter.
using System;

namespace BeefEmu.GB;

class GbSquare1
{
	GbApu mApu;
	public bool enable;

	public int sweepFrequency; // n3
	public bool sweepDirection;
	public int sweepShift; // n3
	public bool sweepNegate;
	public int duty; // n2
	public uint32 length;
	public int envelopeVolume; // n4
	public bool envelopeDirection;
	public int envelopeFrequency; // n3
	public int frequency; // n11
	public bool counter;

	public int sample; // n4
	public int output; // i16
	public bool dutyOutput;
	public int phase; // n3
	public uint32 period;
	public int envelopePeriod; // n3
	public int sweepPeriod; // n3
	public int frequencyShadow; // s32
	public bool sweepEnable;
	public int volume; // n4

	public this(GbApu apu) { mApu = apu; }

	public bool DacEnable => (envelopeVolume != 0 || envelopeDirection);

	public void Run()
	{
		if (period != 0 && --period == 0)
		{
			period = (uint32)(2 * (2048 - frequency));
			phase = (phase + 1) & 7;
			switch (duty)
			{
			case 0: dutyOutput = (phase == 6); // ______-_
			case 1: dutyOutput = (phase >= 6); // ______--
			case 2: dutyOutput = (phase >= 4); // ____----
			default: dutyOutput = (phase <= 5); // ------__
			}
		}

		sample = dutyOutput ? volume : 0;
		if (!enable) sample = 0;

		output = sample;
	}

	public void Sweep(bool update)
	{
		if (!sweepEnable) return;

		sweepNegate = sweepDirection;
		int delta = frequencyShadow >> sweepShift;
		int freq = frequencyShadow + (sweepNegate ? -delta : delta);

		if (freq > 2047)
		{
			enable = false;
		}
		else if (sweepShift != 0 && update)
		{
			frequencyShadow = freq;
			frequency = freq & 2047;
			period = (uint32)(2 * (2048 - frequency));
		}
	}

	public void ClockLength()
	{
		if (counter)
		{
			if (length != 0 && --length == 0) enable = false;
		}
	}

	public void ClockSweep()
	{
		sweepPeriod = (sweepPeriod - 1) & 7;
		if (sweepPeriod == 0)
		{
			sweepPeriod = (sweepFrequency != 0 ? sweepFrequency : 8) & 7;
			if (sweepEnable && sweepFrequency != 0)
			{
				Sweep(true);
				Sweep(false);
			}
		}
	}

	public void ClockEnvelope()
	{
		if (enable && envelopeFrequency != 0)
		{
			envelopePeriod = (envelopePeriod - 1) & 7;
			if (envelopePeriod == 0)
			{
				envelopePeriod = (envelopeFrequency != 0 ? envelopeFrequency : 8) & 7;
				if (!envelopeDirection && volume > 0) volume--;
				if (envelopeDirection && volume < 15) volume++;
			}
		}
	}

	public void Trigger()
	{
		enable = DacEnable;
		period = (uint32)(2 * (2048 - frequency));
		envelopePeriod = (envelopeFrequency != 0 ? envelopeFrequency : 8) & 7;
		volume = envelopeVolume;

		if (length == 0)
		{
			length = 64;
			if ((mApu.mPhase & 1) != 0 && counter) length--;
		}

		frequencyShadow = frequency;
		sweepNegate = false;
		sweepPeriod = (sweepFrequency != 0 ? sweepFrequency : 8) & 7;
		sweepEnable = sweepPeriod != 0 || sweepShift != 0;
		if (sweepShift != 0) Sweep(false);
	}

	public void Power(bool initializeLength = true)
	{
		enable = false;

		sweepFrequency = 0;
		sweepDirection = false;
		sweepShift = 0;
		sweepNegate = false;
		duty = 0;
		envelopeVolume = 0;
		envelopeDirection = false;
		envelopeFrequency = 0;
		frequency = 0;
		counter = false;

		output = 0;
		dutyOutput = false;
		phase = 0;
		period = 0;
		envelopePeriod = 0;
		sweepPeriod = 0;
		frequencyShadow = 0;
		sweepEnable = false;
		volume = 0;

		if (initializeLength) length = 64;
	}
}

class GbSquare2
{
	GbApu mApu;
	public bool enable;

	public int duty; // n2
	public uint32 length;
	public int envelopeVolume; // n4
	public bool envelopeDirection;
	public int envelopeFrequency; // n3
	public int frequency; // n11
	public bool counter;

	public int sample; // n4
	public int output; // i16
	public bool dutyOutput;
	public int phase; // n3
	public uint32 period;
	public int envelopePeriod; // n3
	public int volume; // n4

	public this(GbApu apu) { mApu = apu; }

	public bool DacEnable => (envelopeVolume != 0 || envelopeDirection);

	public void Run()
	{
		if (period != 0 && --period == 0)
		{
			period = (uint32)(2 * (2048 - frequency));
			phase = (phase + 1) & 7;
			switch (duty)
			{
			case 0: dutyOutput = (phase == 6); // ______-_
			case 1: dutyOutput = (phase >= 6); // ______--
			case 2: dutyOutput = (phase >= 4); // ____----
			default: dutyOutput = (phase <= 5); // ------__
			}
		}

		sample = dutyOutput ? volume : 0;
		if (!enable) sample = 0;

		output = sample;
	}

	public void ClockLength()
	{
		if (counter)
		{
			if (length != 0 && --length == 0) enable = false;
		}
	}

	public void ClockEnvelope()
	{
		if (enable && envelopeFrequency != 0)
		{
			envelopePeriod = (envelopePeriod - 1) & 7;
			if (envelopePeriod == 0)
			{
				envelopePeriod = (envelopeFrequency != 0 ? envelopeFrequency : 8) & 7;
				if (!envelopeDirection && volume > 0) volume--;
				if (envelopeDirection && volume < 15) volume++;
			}
		}
	}

	public void Trigger()
	{
		enable = DacEnable;
		period = (uint32)(2 * (2048 - frequency));
		envelopePeriod = (envelopeFrequency != 0 ? envelopeFrequency : 8) & 7;
		volume = envelopeVolume;

		if (length == 0)
		{
			length = 64;
			if ((mApu.mPhase & 1) != 0 && counter) length--;
		}
	}

	public void Power(bool initializeLength = true)
	{
		enable = false;

		duty = 0;
		envelopeVolume = 0;
		envelopeDirection = false;
		envelopeFrequency = 0;
		frequency = 0;
		counter = false;

		output = 0;
		dutyOutput = false;
		phase = 0;
		period = 0;
		envelopePeriod = 0;
		volume = 0;

		if (initializeLength) length = 64;
	}
}

class GbWave
{
	GbApu mApu;
	public bool enable;

	public bool dacEnable;
	public int volume; // n2
	public int frequency; // n11
	public bool counter;
	public uint8[16] pattern;

	public int sample; // n4
	public int output; // i16
	public uint32 length;
	public uint32 period;
	public int patternOffset; // n5
	public int patternSample; // n4
	public uint32 patternHold;

	public this(GbApu apu) { mApu = apu; }

	int GetPattern(int offset) => (pattern[(offset & 31) >> 1] >> ((offset & 1) != 0 ? 0 : 4)) & 15;

	public void Run()
	{
		if (patternHold != 0) patternHold--;

		if (period != 0 && --period == 0)
		{
			period = (uint32)(2048 - frequency);
			patternOffset = (patternOffset + 1) & 31;
			patternSample = GetPattern(patternOffset);
			patternHold = 1;
		}

		int[4] shift = .(4, 0, 1, 2); // 0%, 100%, 50%, 25%
		sample = patternSample >> shift[volume];
		if (!enable) sample = 0;

		output = sample;
	}

	public void ClockLength()
	{
		if (counter)
		{
			if (length != 0 && --length == 0) enable = false;
		}
	}

	public void Trigger()
	{
		if (!mApu.mGb.mCgb && patternHold != 0)
		{
			// DMG,SGB trigger while channel is being read corrupts wave RAM
			if ((patternOffset >> 1) <= 3)
			{
				// if current pattern is with 0-3; only byte 0 is corrupted
				pattern[0] = pattern[patternOffset >> 1];
			}
			else
			{
				// if current pattern is within 4-15; pattern&~3 is copied to pattern[0-3]
				int b = (patternOffset >> 1) & ~3;
				pattern[0] = pattern[b + 0];
				pattern[1] = pattern[b + 1];
				pattern[2] = pattern[b + 2];
				pattern[3] = pattern[b + 3];
			}
		}

		enable = dacEnable;
		period = (uint32)(2048 - frequency + 2);
		patternOffset = 0;
		patternSample = 0;
		patternHold = 0;

		if (length == 0)
		{
			length = 256;
			if ((mApu.mPhase & 1) != 0 && counter) length--;
		}
	}

	public uint8 ReadRAM(int address, uint8 data)
	{
		if (enable)
		{
			if (!mApu.mGb.mCgb && patternHold == 0) return data;
			return pattern[patternOffset >> 1];
		}
		else
		{
			return pattern[address & 15];
		}
	}

	public void WriteRAM(int address, uint8 data)
	{
		if (enable)
		{
			if (!mApu.mGb.mCgb && patternHold == 0) return;
			pattern[patternOffset >> 1] = data;
		}
		else
		{
			pattern[address & 15] = data;
		}
	}

	public void Power(bool initializeLength = true)
	{
		enable = false;

		dacEnable = false;
		volume = 0;
		frequency = 0;
		counter = false;

		output = 0;
		period = 0;
		patternOffset = 0;
		patternSample = 0;
		patternHold = 0;

		if (initializeLength) length = 256;
	}
}

class GbNoise
{
	GbApu mApu;
	public bool enable;

	public int envelopeVolume; // n4
	public bool envelopeDirection;
	public int envelopeFrequency; // n3
	public int frequency; // n4
	public bool narrow;
	public int divisor; // n3
	public bool counter;

	public int sample; // n4
	public int output; // i16
	public uint32 length;
	public int envelopePeriod; // n3
	public int volume; // n4
	public uint32 period;
	public int lfsr; // n15

	public this(GbApu apu) { mApu = apu; }

	public bool DacEnable => (envelopeVolume != 0 || envelopeDirection);

	public uint32 GetPeriod()
	{
		uint32[8] table = .(4, 8, 16, 24, 32, 40, 48, 56);
		return table[divisor] << frequency;
	}

	public void Run()
	{
		if (period != 0 && --period == 0)
		{
			period = GetPeriod();
			if (frequency < 14)
			{
				int bit = (lfsr ^ (lfsr >> 1)) & 1;
				lfsr = ((lfsr >> 1) ^ (bit << (narrow ? 6 : 14))) & 0x7fff;
			}
		}

		sample = (lfsr & 1) != 0 ? 0 : volume;
		if (!enable) sample = 0;

		output = sample;
	}

	public void ClockLength()
	{
		if (counter)
		{
			if (length != 0 && --length == 0) enable = false;
		}
	}

	public void ClockEnvelope()
	{
		if (enable && envelopeFrequency != 0)
		{
			envelopePeriod = (envelopePeriod - 1) & 7;
			if (envelopePeriod == 0)
			{
				envelopePeriod = (envelopeFrequency != 0 ? envelopeFrequency : 8) & 7;
				if (!envelopeDirection && volume > 0) volume--;
				if (envelopeDirection && volume < 15) volume++;
			}
		}
	}

	public void Trigger()
	{
		enable = DacEnable;
		lfsr = 0x7fff;
		envelopePeriod = (envelopeFrequency != 0 ? envelopeFrequency : 8) & 7;
		volume = envelopeVolume;

		if (length == 0)
		{
			length = 64;
			if ((mApu.mPhase & 1) != 0 && counter) length--;
		}
	}

	public void Power(bool initializeLength = true)
	{
		enable = false;

		envelopeVolume = 0;
		envelopeDirection = false;
		envelopeFrequency = 0;
		frequency = 0;
		narrow = false;
		divisor = 0;
		counter = false;

		output = 0;
		envelopePeriod = 0;
		volume = 0;
		period = 0;
		lfsr = 0;

		if (initializeLength) length = 64;
	}
}

class GbApu
{
	public const int kOutRate = 48000;
	const int kInRate = 2 * 1024 * 1024;

	public Gb mGb;
	public GbCpu mCpu;
	public GbThread mTh;

	public GbSquare1 mSquare1;
	public GbSquare2 mSquare2;
	public GbWave mWave;
	public GbNoise mNoise;

	// Sequencer
	public bool seqLeftEnable;
	public int seqLeftVolume; // n3
	public bool seqRightEnable;
	public int seqRightVolume; // n3
	public bool[4] seqLeftCh;  // square1, square2, wave, noise
	public bool[4] seqRightCh;
	public bool seqEnable;
	public int seqCenter, seqLeft, seqRight; // i16

	public int mPhase; // n3: high 3-bits of clock counter
	public int mCycle; // n12: low 12-bits of clock counter

	// resampler
	int64 mAccL, mAccR;
	int mAccCount;
	int mResPhase;
	float mHpL, mHpR, mPrevL, mPrevR;
	float[] mRing = new float[32768] ~ delete _;
	int mRingRead, mRingCount;

	public this(Gb gb)
	{
		mGb = gb;
		mSquare1 = new .(this);
		mSquare2 = new .(this);
		mWave = new .(this);
		mNoise = new .(this);
	}

	public ~this()
	{
		delete mSquare1;
		delete mSquare2;
		delete mWave;
		delete mNoise;
	}

	public void Power()
	{
		mTh.uniqueID = 3;
		mTh.SetFrequency(2 * 1024 * 1024);
		mTh.clock = 0;

		mSquare1.Power();
		mSquare2.Power();
		mWave.Power();
		mNoise.Power();
		SequencerPower();
		mPhase = 0;
		mCycle = 0;

		// ares seeds a PRNG here; a fixed pattern keeps headless runs reproducible
		uint32 s = 0x2545F491;
		for (int i < 16)
		{
			s = s * 1664525 + 1013904223;
			mWave.pattern[i] = (uint8)(s >> 24);
		}

		mAccL = 0; mAccR = 0; mAccCount = 0; mResPhase = 0;
		mHpL = 0; mHpR = 0; mPrevL = 0; mPrevR = 0;
		mRingRead = 0; mRingCount = 0;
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
		mSquare1.Run();
		mSquare2.Run();
		mWave.Run();
		mNoise.Run();
		SequencerRun();
		Frame(seqLeft / 32768.0f, seqRight / 32768.0f);

		if (mCycle == 0) // 512hz
		{
			if (mPhase == 0 || mPhase == 2 || mPhase == 4 || mPhase == 6) // 256hz
			{
				mSquare1.ClockLength();
				mSquare2.ClockLength();
				mWave.ClockLength();
				mNoise.ClockLength();
			}
			if (mPhase == 2 || mPhase == 6) // 128hz
			{
				mSquare1.ClockSweep();
			}
			if (mPhase == 7) // 64hz
			{
				mSquare1.ClockEnvelope();
				mSquare2.ClockEnvelope();
				mNoise.ClockEnvelope();
			}
			mPhase = (mPhase + 1) & 7;
		}
		mCycle = (mCycle + 1) & 0xfff;

		mTh.Step(1);
	}

	// ---- output ----------------------------------------------------------------------------------

	void Frame(float left, float right)
	{
		mAccL += (int64)(left * 65536.0f);
		mAccR += (int64)(right * 65536.0f);
		mAccCount++;
		mResPhase += kOutRate;
		if (mResPhase >= kInRate)
		{
			mResPhase -= kInRate;
			float l = (float)mAccL / (65536.0f * mAccCount);
			float r = (float)mAccR / (65536.0f * mAccCount);
			mAccL = 0; mAccR = 0; mAccCount = 0;

			// 20 Hz one-pole high-pass
			const float alpha = 0.99738f;
			mHpL = alpha * (mHpL + l - mPrevL);
			mHpR = alpha * (mHpR + r - mPrevR);
			mPrevL = l;
			mPrevR = r;

			if (mRingCount + 2 > mRing.Count)
			{
				// nobody is draining (headless): drop the oldest frame
				mRingRead = (mRingRead + 2) % mRing.Count;
				mRingCount -= 2;
			}
			int w = (mRingRead + mRingCount) % mRing.Count;
			mRing[w] = mHpL;
			mRing[(w + 1) % mRing.Count] = mHpR;
			mRingCount += 2;
		}
	}

	public int Drain(float* dst, int maxFloats)
	{
		int n = Math.Min(maxFloats & ~1, mRingCount);
		for (int i < n)
		{
			dst[i] = mRing[mRingRead];
			mRingRead = (mRingRead + 1) % mRing.Count;
		}
		mRingCount -= n;
		return n;
	}

	// ---- sequencer.cpp ---------------------------------------------------------------------------

	void SequencerRun()
	{
		if (seqEnable == false)
		{
			seqCenter = 0;
			seqLeft = 0;
			seqRight = 0;
			return;
		}

		int sample = 0;
		sample += mSquare1.output;
		sample += mSquare2.output;
		sample += mWave.output;
		sample += mNoise.output;
		seqCenter = (sample * 512) - 16384;

		sample = 0;
		if (seqLeftCh[0]) sample += mSquare1.output;
		if (seqLeftCh[1]) sample += mSquare2.output;
		if (seqLeftCh[2]) sample += mWave.output;
		if (seqLeftCh[3]) sample += mNoise.output;
		sample = (sample * 512) - 16384;
		sample = (sample * (seqLeftVolume + 1)) / 8;
		seqLeft = sample;

		sample = 0;
		if (seqRightCh[0]) sample += mSquare1.output;
		if (seqRightCh[1]) sample += mSquare2.output;
		if (seqRightCh[2]) sample += mWave.output;
		if (seqRightCh[3]) sample += mNoise.output;
		sample = (sample * 512) - 16384;
		sample = (sample * (seqRightVolume + 1)) / 8;
		seqRight = sample;

		// reduce audio volume
		seqCenter >>= 1;
		seqLeft >>= 1;
		seqRight >>= 1;
	}

	void SequencerPower()
	{
		seqLeftEnable = false;
		seqLeftVolume = 0;
		seqRightEnable = false;
		seqRightVolume = 0;
		for (int i < 4) { seqLeftCh[i] = false; seqRightCh[i] = false; }
		seqEnable = false;

		seqCenter = 0;
		seqLeft = 0;
		seqRight = 0;
	}

	// ---- io.cpp ----------------------------------------------------------------------------------

	// readIO at cycle 2 (NR52 is cycle independent and is also queried by the CPU at cycle 4)
	public uint8 ReadIO(uint32 address, uint8 data)
	{
		if (mGb.mCgb)
		{
			// PCM12
			if (address == 0xff76) return (uint8)((mSquare1.sample & 15) | ((mSquare2.sample & 15) << 4));
			// PCM34
			if (address == 0xff77) return (uint8)((mWave.sample & 15) | ((mNoise.sample & 15) << 4));
		}

		if (address < 0xff10 || address > 0xff3f) return data;

		int d = data;
		switch (address)
		{
		case 0xff10: // NR10
			return (uint8)((d & 0x80) | mSquare1.sweepShift | (mSquare1.sweepDirection ? 8 : 0) | (mSquare1.sweepFrequency << 4));
		case 0xff11: return (uint8)((d & 0x3f) | (mSquare1.duty << 6)); // NR11
		case 0xff12: // NR12
			return (uint8)(mSquare1.envelopeFrequency | (mSquare1.envelopeDirection ? 8 : 0) | (mSquare1.envelopeVolume << 4));
		case 0xff13: return data; // NR13
		case 0xff14: return (uint8)((d & ~0x40) | (mSquare1.counter ? 0x40 : 0)); // NR14
		case 0xff15: return data; // NR20
		case 0xff16: return (uint8)((d & 0x3f) | (mSquare2.duty << 6)); // NR21
		case 0xff17: // NR22
			return (uint8)(mSquare2.envelopeFrequency | (mSquare2.envelopeDirection ? 8 : 0) | (mSquare2.envelopeVolume << 4));
		case 0xff18: return data; // NR23
		case 0xff19: return (uint8)((d & ~0x40) | (mSquare2.counter ? 0x40 : 0)); // NR24
		case 0xff1a: return (uint8)((d & 0x7f) | (mWave.dacEnable ? 0x80 : 0)); // NR30
		case 0xff1b: return data; // NR31
		case 0xff1c: return (uint8)((d & ~0x60) | (mWave.volume << 5)); // NR32
		case 0xff1d: return data; // NR33
		case 0xff1e: return (uint8)((d & ~0x40) | (mWave.counter ? 0x40 : 0)); // NR34
		case 0xff1f: return data; // NR40
		case 0xff20: return data; // NR41
		case 0xff21: // NR42
			return (uint8)(mNoise.envelopeFrequency | (mNoise.envelopeDirection ? 8 : 0) | (mNoise.envelopeVolume << 4));
		case 0xff22: // NR43
			return (uint8)(mNoise.divisor | (mNoise.narrow ? 8 : 0) | (mNoise.frequency << 4));
		case 0xff23: return (uint8)((d & ~0x40) | (mNoise.counter ? 0x40 : 0)); // NR44
		case 0xff24: // NR50
			return (uint8)(seqRightVolume | (seqRightEnable ? 8 : 0) | (seqLeftVolume << 4) | (seqLeftEnable ? 0x80 : 0));
		case 0xff25: // NR51
			return (uint8)((seqRightCh[0] ? 1 : 0) | (seqRightCh[1] ? 2 : 0) | (seqRightCh[2] ? 4 : 0) | (seqRightCh[3] ? 8 : 0)
				| (seqLeftCh[0] ? 0x10 : 0) | (seqLeftCh[1] ? 0x20 : 0) | (seqLeftCh[2] ? 0x40 : 0) | (seqLeftCh[3] ? 0x80 : 0));
		case 0xff26: // NR52
			return (uint8)((d & 0x70) | (mSquare1.enable ? 1 : 0) | (mSquare2.enable ? 2 : 0) | (mWave.enable ? 4 : 0)
				| (mNoise.enable ? 8 : 0) | (seqEnable ? 0x80 : 0));
		default: {}
		}

		if (address >= 0xff30 && address <= 0xff3f) return mWave.ReadRAM((int)(address & 15), data);

		return data;
	}

	public void WriteIO(uint32 cycle, uint32 address, uint8 data)
	{
		var data;
		if (address < 0xff10 || address > 0xff3f) return;

		if (!seqEnable)
		{
			bool valid = address == 0xff26; // NR52
			if (!mGb.mCgb)
			{
				// NRx1 length is writable only on DMG,SGB; not on CGB
				if (address == 0xff11) { valid = true; data &= 0x3f; } // NR11; duty is not writable (remains 0)
				if (address == 0xff16) { valid = true; data &= 0x3f; } // NR21; duty is not writable (remains 0)
				if (address == 0xff1b) valid = true; // NR31
				if (address == 0xff20) valid = true; // NR41
			}
			if (!valid) return;
		}

		bool c2 = cycle == 2;
		bool c4 = cycle == 4;

		// NR10
		if (address == 0xff10 && c2)
		{
			if (mSquare1.sweepEnable && mSquare1.sweepNegate && (data & 8) == 0) mSquare1.enable = false;
			mSquare1.sweepShift = data & 7;
			mSquare1.sweepDirection = (data & 8) != 0;
			mSquare1.sweepFrequency = (data >> 4) & 7;
			return;
		}

		// NR11
		if (address == 0xff11 && c2)
		{
			mSquare1.length = (uint32)(64 - (data & 0x3f));
			mSquare1.duty = (data >> 6) & 3;
			return;
		}

		// NR12
		if (address == 0xff12 && c2)
		{
			mSquare1.envelopeFrequency = data & 7;
			mSquare1.envelopeDirection = (data & 8) != 0;
			mSquare1.envelopeVolume = (data >> 4) & 15;
			if (!mSquare1.DacEnable) mSquare1.enable = false;
			return;
		}

		// NR13
		if (address == 0xff13 && c2)
		{
			mSquare1.frequency = (mSquare1.frequency & 0x700) | data;
			return;
		}

		// NR14
		if (address == 0xff14 && c4)
		{
			if ((mPhase & 1) != 0 && !mSquare1.counter && (data & 0x40) != 0)
			{
				if (mSquare1.length != 0 && --mSquare1.length == 0) mSquare1.enable = false;
			}
			mSquare1.frequency = (mSquare1.frequency & 0xff) | (((int)data & 7) << 8);
			mSquare1.counter = (data & 0x40) != 0;
			if ((data & 0x80) != 0) mSquare1.Trigger();
			return;
		}

		// NR20
		if (address == 0xff15 && c2) return;

		// NR21
		if (address == 0xff16 && c2)
		{
			mSquare2.length = (uint32)(64 - (data & 0x3f));
			mSquare2.duty = (data >> 6) & 3;
			return;
		}

		// NR22
		if (address == 0xff17 && c2)
		{
			mSquare2.envelopeFrequency = data & 7;
			mSquare2.envelopeDirection = (data & 8) != 0;
			mSquare2.envelopeVolume = (data >> 4) & 15;
			if (!mSquare2.DacEnable) mSquare2.enable = false;
			return;
		}

		// NR23
		if (address == 0xff18 && c2)
		{
			mSquare2.frequency = (mSquare2.frequency & 0x700) | data;
			return;
		}

		// NR24
		if (address == 0xff19 && c4)
		{
			if ((mPhase & 1) != 0 && !mSquare2.counter && (data & 0x40) != 0)
			{
				if (mSquare2.length != 0 && --mSquare2.length == 0) mSquare2.enable = false;
			}
			mSquare2.frequency = (mSquare2.frequency & 0xff) | (((int)data & 7) << 8);
			mSquare2.counter = (data & 0x40) != 0;
			if ((data & 0x80) != 0) mSquare2.Trigger();
			return;
		}

		// NR30
		if (address == 0xff1a && c2)
		{
			mWave.dacEnable = (data & 0x80) != 0;
			if (!mWave.dacEnable) mWave.enable = false;
			return;
		}

		// NR31
		if (address == 0xff1b && c2)
		{
			mWave.length = (uint32)(256 - (int)data);
			return;
		}

		// NR32
		if (address == 0xff1c && c2)
		{
			mWave.volume = (data >> 5) & 3;
			return;
		}

		// NR33
		if (address == 0xff1d && c2)
		{
			mWave.frequency = (mWave.frequency & 0x700) | data;
			return;
		}

		// NR34
		if (address == 0xff1e && c4)
		{
			if ((mPhase & 1) != 0 && !mWave.counter && (data & 0x40) != 0)
			{
				if (mWave.length != 0 && --mWave.length == 0) mWave.enable = false;
			}
			mWave.frequency = (mWave.frequency & 0xff) | (((int)data & 7) << 8);
			mWave.counter = (data & 0x40) != 0;
			if ((data & 0x80) != 0) mWave.Trigger();
			return;
		}

		// NR40
		if (address == 0xff1f && c2) return;

		// NR41
		if (address == 0xff20 && c2)
		{
			mNoise.length = (uint32)(64 - (data & 0x3f));
			return;
		}

		// NR42
		if (address == 0xff21 && c2)
		{
			mNoise.envelopeFrequency = data & 7;
			mNoise.envelopeDirection = (data & 8) != 0;
			mNoise.envelopeVolume = (data >> 4) & 15;
			if (!mNoise.DacEnable) mNoise.enable = false;
			return;
		}

		// NR43
		if (address == 0xff22 && c2)
		{
			mNoise.divisor = data & 7;
			mNoise.narrow = (data & 8) != 0;
			mNoise.frequency = (data >> 4) & 15;
			mNoise.period = mNoise.GetPeriod();
			return;
		}

		// NR44
		if (address == 0xff23 && c4)
		{
			if ((mPhase & 1) != 0 && !mNoise.counter && (data & 0x40) != 0)
			{
				if (mNoise.length != 0 && --mNoise.length == 0) mNoise.enable = false;
			}
			mNoise.counter = (data & 0x40) != 0;
			if ((data & 0x80) != 0) mNoise.Trigger();
			return;
		}

		// NR50
		if (address == 0xff24 && c2)
		{
			seqRightVolume = data & 7;
			seqRightEnable = (data & 8) != 0;
			seqLeftVolume = (data >> 4) & 7;
			seqLeftEnable = (data & 0x80) != 0;
			return;
		}

		// NR51
		if (address == 0xff25 && c2)
		{
			seqRightCh[0] = (data & 1) != 0;
			seqRightCh[1] = (data & 2) != 0;
			seqRightCh[2] = (data & 4) != 0;
			seqRightCh[3] = (data & 8) != 0;
			seqLeftCh[0] = (data & 0x10) != 0;
			seqLeftCh[1] = (data & 0x20) != 0;
			seqLeftCh[2] = (data & 0x40) != 0;
			seqLeftCh[3] = (data & 0x80) != 0;
			return;
		}

		// NR52
		if (address == 0xff26 && c4)
		{
			bool en = (data & 0x80) != 0;
			if (seqEnable != en)
			{
				seqEnable = en;
				if (!seqEnable)
				{
					bool resetLengthCounters = mGb.mCgb;
					mSquare1.Power(resetLengthCounters);
					mSquare2.Power(resetLengthCounters);
					mWave.Power(resetLengthCounters);
					mNoise.Power(resetLengthCounters);
					SequencerPower();
				}
				else
				{
					mPhase = 0;
				}
			}
			return;
		}

		if (address >= 0xff30 && address <= 0xff3f && c2)
		{
			mWave.WriteRAM((int)(address & 15), data);
			return;
		}
	}
}
