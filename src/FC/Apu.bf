// Ported from ares (ISC license), ares/fc/apu/*.cpp
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
//
// One Tick() == one APU::main() (== one CPU cycle). Registers that are n3/n4/n5/n11/n15/n16 in ares
// wrap at their own width, so every ++/-- below masks explicitly.
using System;
using System.Collections;

namespace BeefEmu.FC;

class Apu
{
	static readonly uint8[32] sLengthTable = .(
		0x0a, 0xfe, 0x14, 0x02, 0x28, 0x04, 0x50, 0x06,
		0xa0, 0x08, 0x3c, 0x0a, 0x0e, 0x0c, 0x1a, 0x0e,
		0x0c, 0x10, 0x18, 0x12, 0x30, 0x14, 0x60, 0x16,
		0xc0, 0x18, 0x48, 0x1a, 0x10, 0x1c, 0x20, 0x1e);

	static readonly uint16[16] sNoisePeriodNTSC = .(4, 8, 16, 32, 64, 96, 128, 160, 202, 254, 380, 508, 762, 1016, 2034, 4068);
	static readonly uint16[16] sNoisePeriodPAL = .(4, 8, 14, 30, 60, 88, 118, 148, 188, 236, 354, 472, 708, 944, 1890, 3778);
	static readonly uint16[16] sDmcPeriodNTSC = .(428, 380, 340, 320, 286, 254, 226, 214, 190, 160, 142, 128, 106, 84, 72, 54);
	static readonly uint16[16] sDmcPeriodPAL = .(398, 354, 316, 298, 276, 236, 210, 198, 176, 148, 132, 118, 98, 78, 66, 50);

	static readonly uint16[12] sFramePeriodNTSC = .(7457, 7456, 7458, 7457, 1, 1, 7457, 7456, 7458, 7458, 7452, 1);
	static readonly uint16[12] sFramePeriodPAL = .(8313, 8314, 8312, 8313, 1, 1, 8313, 8314, 8312, 8320, 8312, 1);

	static readonly uint8[32] sDutyTable = .(
		0, 0, 0, 0, 0, 0, 0, 1,  //12.5%
		0, 0, 0, 0, 0, 0, 1, 1,  //25.0%
		0, 0, 0, 0, 1, 1, 1, 1,  //50.0%
		1, 1, 1, 1, 1, 1, 0, 0); //25.0% (negated)

	// ---- components ------------------------------------------------------------------------

	public class Length
	{
		public uint8 mCounter;
		public bool mHalt;
		public bool mEnable;
		bool mDelayHalt;
		bool mNewHalt;
		bool mDelayCounter;
		uint8 mCounterIndex;

		public void Main()
		{
			if (!mHalt && mCounter != 0)
				mCounter--;

			if (mDelayHalt)
			{
				mDelayHalt = false;
				mHalt = mNewHalt;
			}

			if (mDelayCounter)
			{
				mDelayCounter = false;
				if (mCounter == 0)
					mCounter = sLengthTable[mCounterIndex];
			}
		}

		public void Power(bool reset, bool isTriangle)
		{
			mEnable = false;

			if (!reset || !isTriangle)
			{
				mCounter = 0;
				mHalt = false;
				mDelayHalt = false;
				mNewHalt = false;
				mDelayCounter = false;
				mCounterIndex = 0;
			}
		}

		public void SetEnable(bool value)
		{
			mEnable = value;
			if (!mEnable)
				mCounter = 0;
		}

		public void SetHalt(bool lengthClocking, bool value)
		{
			if (!lengthClocking)
				mHalt = value;
			else
			{
				mDelayHalt = true;
				mNewHalt = value;
			}
		}

		public void SetCounter(bool lengthClocking, uint8 index)
		{
			if (mEnable)
			{
				if (!lengthClocking)
					mCounter = sLengthTable[index];
				else
				{
					mDelayCounter = true;
					mCounterIndex = index;
				}
			}
		}
	}

	public class Envelope
	{
		public uint8 mSpeed;           // n4
		public bool mUseSpeedAsVolume;
		public bool mLoopMode;
		public bool mReloadDecay;
		uint8 mDecayCounter;
		uint8 mDecayVolume;            // n4

		public uint32 Volume() => mUseSpeedAsVolume ? mSpeed : mDecayVolume;

		public void Clock()
		{
			if (mReloadDecay)
			{
				mReloadDecay = false;
				mDecayVolume = 0xf;
				mDecayCounter = (uint8)(mSpeed + 1);
				return;
			}

			mDecayCounter--;
			if (mDecayCounter == 0)
			{
				mDecayCounter = (uint8)(mSpeed + 1);
				if (mDecayVolume != 0 || mLoopMode)
					mDecayVolume = (uint8)((mDecayVolume - 1) & 0xf);
			}
		}

		public void Reset()
		{
			mSpeed = 0; mUseSpeedAsVolume = false; mLoopMode = false; mReloadDecay = false;
			mDecayCounter = 0; mDecayVolume = 0;
		}
	}

	public class Sweep
	{
		public uint8 mShift;
		public bool mDecrement;
		public uint8 mPeriod;          // n3
		uint8 mCounter = 1;
		public bool mEnable;
		public bool mReload;
		public uint32 mPulsePeriod;    // n11

		public bool CheckPeriod()
		{
			if (mPulsePeriod > 0x7ff) return false;

			if (!mDecrement)
			{
				if (((mPulsePeriod + (mPulsePeriod >> mShift)) & 0x800) != 0) return false;
			}

			return true;
		}

		public void Clock(uint32 channel)
		{
			mCounter--;
			if (mCounter == 0)
			{
				mCounter = (uint8)(mPeriod + 1);
				if (mEnable && mShift != 0 && mPulsePeriod > 8)
				{
					int32 delta = (int32)(mPulsePeriod >> mShift);

					if (mDecrement)
					{
						mPulsePeriod = (uint32)((int32)mPulsePeriod - delta) & 0x7ff;
						if (channel == 0) mPulsePeriod = (mPulsePeriod - 1) & 0x7ff;
					}
					else if ((int32)mPulsePeriod + delta < 0x800)
					{
						mPulsePeriod = (uint32)((int32)mPulsePeriod + delta) & 0x7ff;
					}
				}
			}

			if (mReload)
			{
				mReload = false;
				mCounter = (uint8)(mPeriod + 1);
			}
		}

		public void Reset()
		{
			mShift = 0; mDecrement = false; mPeriod = 0; mCounter = 1; mEnable = false; mReload = false; mPulsePeriod = 0;
		}
	}

	public class Pulse
	{
		public Length mLength = new .() ~ delete _;
		public Envelope mEnvelope = new .() ~ delete _;
		public Sweep mSweep = new .() ~ delete _;

		public uint32 mPeriodCounter; // n16
		public uint8 mDuty;           // n2
		public uint8 mDutyCounter;    // n3
		public uint32 mPeriod;        // n11

		public uint8 Clock()
		{
			if (!mSweep.CheckPeriod()) return 0;
			if (mLength.mCounter == 0) return 0;

			uint8 result = sDutyTable[mDuty * 8 + mDutyCounter] != 0 ? (uint8)mEnvelope.Volume() : 0;
			if (mSweep.mPulsePeriod < 0x008) result = 0;

			mPeriodCounter = (mPeriodCounter - 1) & 0xffff;
			if (mPeriodCounter == 0)
			{
				mPeriodCounter = (mSweep.mPulsePeriod + 1) * 2;
				mDutyCounter = (uint8)((mDutyCounter - 1) & 7);
			}

			return result;
		}

		public void Power(bool reset)
		{
			mLength.Power(reset, false);
			mEnvelope.Reset();
			mSweep.Reset();

			mPeriodCounter = 1;
			mDuty = 0;
			mDutyCounter = 0;
			mPeriod = 0;
		}
	}

	public class Triangle
	{
		public Length mLength = new .() ~ delete _;

		public uint32 mPeriodCounter; // n16
		public uint8 mLinearLength;   // n7 (n8 field)
		public uint32 mPeriod;        // n11
		public uint8 mStepCounter;    // n5
		public uint8 mLinearLengthCounter;
		public bool mReloadLinear;

		public void ClockLinearLength()
		{
			if (mReloadLinear)
			{
				mLinearLengthCounter = mLinearLength;
			}
			else if (mLinearLengthCounter != 0)
			{
				mLinearLengthCounter--;
			}

			if (!mLength.mHalt) mReloadLinear = false;
		}

		public uint8 Clock()
		{
			uint8 result = (uint8)(mStepCounter & 0x0f);
			if ((mStepCounter & 0x10) == 0) result ^= 0x0f;
			if (mLength.mCounter == 0 || mLinearLengthCounter == 0) return result;

			mPeriodCounter = (mPeriodCounter - 1) & 0xffff;
			if (mPeriodCounter == 0)
			{
				mStepCounter = (uint8)((mStepCounter + 1) & 0x1f);
				mPeriodCounter = mPeriod + 1;
			}

			return result;
		}

		public void Power(bool reset)
		{
			mLength.Power(reset, true);

			mPeriodCounter = 1;
			mLinearLength = 0;
			mPeriod = 0;
			mStepCounter = 16;
			mLinearLengthCounter = 0;
			mReloadLinear = false;
		}
	}

	public class Noise
	{
		Apu mApu;
		public Length mLength = new .() ~ delete _;
		public Envelope mEnvelope = new .() ~ delete _;

		public uint32 mPeriodCounter; // n16
		public uint8 mPeriod;         // n4
		public bool mShortMode;
		uint32 mLfsr;                 // n15

		public this(Apu apu) { mApu = apu; }

		public uint8 Clock()
		{
			if (mLength.mCounter == 0) return 0;

			uint8 result = (mLfsr & 1) != 0 ? (uint8)mEnvelope.Volume() : 0;

			mPeriodCounter = (mPeriodCounter - 1) & 0xffff;
			if (mPeriodCounter == 0)
			{
				uint32 feedback;

				if (mShortMode)
					feedback = ((mLfsr >> 0) & 1) ^ ((mLfsr >> 6) & 1);
				else
					feedback = ((mLfsr >> 0) & 1) ^ ((mLfsr >> 1) & 1);

				mLfsr = ((mLfsr >> 1) | (feedback << 14)) & 0x7fff;
				mPeriodCounter = mApu.mSys.IsPal ? sNoisePeriodPAL[mPeriod] : sNoisePeriodNTSC[mPeriod];
			}

			return result;
		}

		public void Power(bool reset)
		{
			mLength.Power(reset, false);
			mEnvelope.Reset();

			mPeriodCounter = 1;
			mPeriod = 0;
			mShortMode = false;
			mLfsr = 1;
		}
	}

	public class Dmc
	{
		Apu mApu;
		public uint32 mLengthCounter;  // n16
		public uint32 mPeriodCounter;  // n16
		public bool mIrqPending;
		public uint8 mPeriod;          // n4
		public bool mIrqEnable;
		public bool mLoopMode;
		uint8 mDacLatch;
		public uint8 mAddressLatch;
		public uint8 mLengthLatch;
		uint32 mReadAddress;           // n15
		uint8 mBitCounter;             // n3
		bool mDmaBufferValid;
		uint8 mDmaBuffer;
		bool mSampleValid;
		uint8 mSample;
		uint8 mDmaDelayCounter;

		public this(Apu apu) { mApu = apu; }

		public uint8 DacLatch { get => mDacLatch; set { mDacLatch = value; } }

		public uint16 DmaAddress() => (uint16)(0x8000 | mReadAddress);

		public void Start()
		{
			if (mLengthCounter == 0)
			{
				mReadAddress = (0x4000U + ((uint32)mAddressLatch << 6)) & 0x7fff;
				mLengthCounter = (((uint32)mLengthLatch << 4) + 1) & 0xffff;

				if (!mDmaBufferValid)
					mDmaDelayCounter = (mPeriodCounter & 1) != 0 ? 2 : 3;
			}
		}

		public void Stop()
		{
			mLengthCounter = 0;
		}

		public uint8 Clock()
		{
			uint8 result = mDacLatch;

			mPeriodCounter = (mPeriodCounter - 1) & 0xffff;
			if (mPeriodCounter == 0)
			{
				if (mSampleValid)
				{
					int32 delta = ((((int32)mSample >> mBitCounter) & 1) << 2) - 2;
					uint32 data = (uint32)((int32)mDacLatch + delta);
					if ((data & 0x80) == 0) mDacLatch = (uint8)data;
				}

				mBitCounter = (uint8)((mBitCounter + 1) & 7);
				if (mBitCounter == 0)
				{
					if (mDmaBufferValid)
					{
						mSampleValid = true;
						mSample = mDmaBuffer;
						mDmaBufferValid = false;

						if (mLengthCounter > 0)
							mApu.mSys.mCpu.DmcDMAPending();
					}
					else
					{
						mSampleValid = false;
					}
				}

				mPeriodCounter = mApu.mSys.IsPal ? sDmcPeriodPAL[mPeriod] : sDmcPeriodNTSC[mPeriod];
			}

			if (mDmaDelayCounter > 0)
			{
				mDmaDelayCounter--;
				if (mDmaDelayCounter == 0)
					mApu.mSys.mCpu.DmcDMAPending();
			}

			return result;
		}

		public void Power(bool reset)
		{
			mLengthCounter = 0;
			mPeriodCounter = mApu.mSys.IsPal ? sDmcPeriodPAL[0] : sDmcPeriodNTSC[0];
			mIrqPending = false;
			mPeriod = 0;
			mIrqEnable = false;
			mLoopMode = false;
			mDacLatch = 0;
			mAddressLatch = 0;
			mLengthLatch = 0;
			mReadAddress = 0;
			mBitCounter = 0;
			mDmaBufferValid = false;
			mDmaBuffer = 0;
			mSampleValid = false;
			mSample = 0;
			mDmaDelayCounter = 0;
		}

		public void SetDMABuffer(uint8 data)
		{
			mDmaBuffer = data;
			mDmaBufferValid = true;
			mLengthCounter = (mLengthCounter - 1) & 0xffff;
			mReadAddress = (mReadAddress + 1) & 0x7fff;

			if (mLengthCounter == 0)
			{
				if (mLoopMode)
				{
					mReadAddress = (0x4000U + ((uint32)mAddressLatch << 6)) & 0x7fff;
					mLengthCounter = (((uint32)mLengthLatch << 4) + 1) & 0xffff;
				}
				else if (mIrqEnable)
				{
					mIrqPending = true;
					mApu.SetIRQ();
				}
			}
		}
	}

	public class FrameCounter
	{
		Apu mApu;
		public bool mIrqInhibit;
		public bool mMode;      // false = 60Hz (4-step), true = 48Hz (5-step)
		public bool mIrqPending;
		public uint8 mStep;     // n3
		public uint32 mCounter; // n16
		bool mOdd;
		public bool mDelayIRQ;
		bool[2] mDelayCounter;

		public this(Apu apu) { mApu = apu; }

		uint32 GetPeriod()
		{
			uint32 idx = (mMode ? 6U : 0U) + mStep;
			return mApu.mSys.IsPal ? sFramePeriodPAL[idx] : sFramePeriodNTSC[idx];
		}

		// Because the CPU writes before the APU clock, the counter must be 1
		public bool LengthClocking() => mCounter == 1 && (mStep == 1 || mStep == 4);

		public void Main()
		{
			mCounter = (mCounter - 1) & 0xffff;
			mOdd = !mOdd;

			if (!mOdd)
			{
				//IRQ is reset on next GET cycle
				if (mDelayIRQ)
				{
					mDelayIRQ = false;
					mIrqPending = false;
					mApu.SetIRQ();
				}

				//counter is reloaded on GET cycle after next
				if (mDelayCounter[0])
				{
					mStep = 0;
					mCounter = GetPeriod();
					if (mMode) mApu.ClockHalfFrame();
				}
				mDelayCounter[0] = mDelayCounter[1];
				mDelayCounter[1] = false;
			}

			if (mCounter != 0) return;

			switch (mStep)
			{
			case 0:
				mStep = 1;
				mApu.ClockQuarterFrame();
			case 1:
				mStep = 2;
				mApu.ClockHalfFrame();
			case 2:
				mStep = 3;
				mApu.ClockQuarterFrame();
			case 3:
				mStep = 4;
				if (!mMode) mIrqPending = true;
			case 4:
				mStep = 5;
				mApu.ClockHalfFrame();
				if (!mMode)
				{
					mIrqPending = true;
					mApu.SetIRQ();
				}
			case 5:
				mStep = 0;
				if (!mMode)
				{
					mIrqPending = !mIrqInhibit;
					mApu.SetIRQ();
				}
			}

			mCounter = GetPeriod();
		}

		public void Power(bool reset)
		{
			mIrqInhibit = false;
			if (!reset) mMode = false;

			mIrqPending = false;
			mStep = 0;
			mCounter = GetPeriod();

			mOdd = true;
			mDelayIRQ = false;
			mDelayCounter[0] = false;
			mDelayCounter[1] = false;
		}

		public void Write(uint8 data)
		{
			mMode = (data & 0x80) != 0;
			mDelayCounter[1] = true;

			mIrqInhibit = (data & 0x40) != 0;
			if (mIrqInhibit)
			{
				mIrqPending = false;
				mApu.SetIRQ();
			}
		}
	}

	// ---- APU -------------------------------------------------------------------------------

	public Famicom mSys;
	public Pulse mPulse1 = new .() ~ delete _;
	public Pulse mPulse2 = new .() ~ delete _;
	public Triangle mTriangle = new .() ~ delete _;
	public Noise mNoise ~ delete _;
	public Dmc mDmc ~ delete _;
	public FrameCounter mFrame ~ delete _;

	uint16[32] mPulseDAC;
	uint16[] mDmcTriangleNoiseDAC = new uint16[128 * 16 * 16] ~ delete _;

	// Output: mono samples at kOutRate, produced by averaging the one-sample-per-CPU-cycle stream
	// and shaped like the ares chain (high-pass 90 Hz / 440 Hz, low-pass 14 kHz, first order).
	public const int32 kOutRate = 48000;
	public List<float> mSamples = new .() ~ delete _;
	double mAccum;
	int32 mAccumCount;
	double mPhase;
	double mCpuFreq;
	double mHp1, mHp1Prev, mHp2, mHp2Prev, mLp;
	double mHpA1, mHpA2, mLpA;

	public this(Famicom sys)
	{
		mSys = sys;
		mNoise = new .(this);
		mDmc = new .(this);
		mFrame = new .(this);

		for (uint32 amp < 32)
		{
			if (amp == 0)
				mPulseDAC[amp] = 0;
			else
				mPulseDAC[amp] = (uint16)(32768.0 * 95.88 / (8128.0 / amp + 100.0));
		}

		for (uint32 dmcAmp < 128)
		{
			for (uint32 triangleAmp < 16)
			{
				for (uint32 noiseAmp < 16)
				{
					uint32 idx = (dmcAmp * 16 + triangleAmp) * 16 + noiseAmp;
					if (dmcAmp == 0 && triangleAmp == 0 && noiseAmp == 0)
						mDmcTriangleNoiseDAC[idx] = 0;
					else
						mDmcTriangleNoiseDAC[idx] = (uint16)(32768.0 * 159.79 /
							(100.0 + 1.0 / (triangleAmp / 8227.0 + noiseAmp / 12241.0 + dmcAmp / 22638.0)));
				}
			}
		}

		// master clock = colorburst * 6; the APU runs once per CPU cycle
		double colorburst = sys.IsPal ? 4433618.75 : 315000000.0 / 88.0;
		mCpuFreq = colorburst * 6.0 / sys.mCpuDivider;
		mHpA1 = Math.Exp(-2.0 * Math.PI_d * 90.0 / kOutRate);
		mHpA2 = Math.Exp(-2.0 * Math.PI_d * 440.0 / kOutRate);
		mLpA = Math.Exp(-2.0 * Math.PI_d * 14000.0 / kOutRate);
	}

	public void Power(bool reset)
	{
		mPulse1.Power(reset);
		mPulse2.Power(reset);
		mTriangle.Power(reset);
		mNoise.Power(reset);
		mDmc.Power(reset);
		mFrame.Power(reset);

		SetIRQ();
	}

	public void Tick()
	{
		uint32 pulseOutput = (uint32)mPulse1.Clock() + mPulse2.Clock();
		uint32 triangleOutput = mTriangle.Clock();
		uint32 noiseOutput = mNoise.Clock();
		uint32 dmcOutput = mDmc.Clock();
		mFrame.Main();

		int32 output = 0;
		output += mPulseDAC[pulseOutput];
		output += mDmcTriangleNoiseDAC[(dmcOutput * 16 + triangleOutput) * 16 + noiseOutput];
		if (output > 32767) output = 32767;
		if (output < -32768) output = -32768;

		Resample(output / 32768.0);

		mSys.mClkApu += mSys.mCpuDivider;
	}

	void Resample(double sample)
	{
		mAccum += sample;
		mAccumCount++;
		mPhase += kOutRate;
		if (mPhase >= mCpuFreq)
		{
			mPhase -= mCpuFreq;
			double x = mAccum / mAccumCount;
			mAccum = 0;
			mAccumCount = 0;

			// first-order high-pass x2, then low-pass
			double y1 = mHpA1 * (mHp1 + x - mHp1Prev);
			mHp1Prev = x; mHp1 = y1;
			double y2 = mHpA2 * (mHp2 + y1 - mHp2Prev);
			mHp2Prev = y1; mHp2 = y2;
			mLp = (1.0 - mLpA) * y2 + mLpA * mLp;

			if (mSamples.Count < kOutRate * 2) // never let an un-drained queue grow without bound
				mSamples.Add((float)mLp);
		}
	}

	public void SetIRQ()
	{
		mSys.mCpu.ApuLine((mFrame.mIrqPending & !mFrame.mIrqInhibit) | mDmc.mIrqPending);
	}

	public uint8 ReadIO(uint16 address)
	{
		uint8 data = mSys.mCpu.mOpenBus;

		switch (address)
		{
		case 0x4015:
			{
				data = (uint8)((data & 0x20)
					| (mPulse1.mLength.mCounter != 0 ? 0x01 : 0)
					| (mPulse2.mLength.mCounter != 0 ? 0x02 : 0)
					| (mTriangle.mLength.mCounter != 0 ? 0x04 : 0)
					| (mNoise.mLength.mCounter != 0 ? 0x08 : 0)
					| (mDmc.mLengthCounter != 0 ? 0x10 : 0)
					//bit 5 is open bus
					| (mFrame.mIrqPending ? 0x40 : 0)
					| (mDmc.mIrqPending ? 0x80 : 0));
				mFrame.mDelayIRQ = true;
				return data;
			}
		}

		return data;
	}

	void WritePulse(Pulse p, uint32 reg, uint8 data)
	{
		switch (reg)
		{
		case 0:
			p.mEnvelope.mSpeed = (uint8)(data & 0xf);
			p.mEnvelope.mUseSpeedAsVolume = (data & 0x10) != 0;
			p.mEnvelope.mLoopMode = (data & 0x20) != 0;
			p.mLength.SetHalt(mFrame.LengthClocking(), (data & 0x20) != 0);
			p.mDuty = (uint8)(data >> 6);
		case 1:
			p.mSweep.mShift = (uint8)(data & 7);
			p.mSweep.mDecrement = (data & 0x08) != 0;
			p.mSweep.mPeriod = (uint8)((data >> 4) & 7);
			p.mSweep.mEnable = (data & 0x80) != 0;
			p.mSweep.mReload = true;
		case 2:
			p.mPeriod = (p.mPeriod & 0x700) | data;
			p.mSweep.mPulsePeriod = (p.mSweep.mPulsePeriod & 0x700) | data;
		case 3:
			p.mPeriod = (p.mPeriod & 0x0ff) | ((uint32)(data & 7) << 8);
			p.mSweep.mPulsePeriod = (p.mSweep.mPulsePeriod & 0x0ff) | ((uint32)(data & 7) << 8);

			p.mDutyCounter = 0;
			p.mEnvelope.mReloadDecay = true;

			p.mLength.SetCounter(mFrame.LengthClocking(), (uint8)(data >> 3));
		}
	}

	public void WriteIO(uint16 address, uint8 data)
	{
		switch (address)
		{
		case 0x4000: WritePulse(mPulse1, 0, data);
		case 0x4001: WritePulse(mPulse1, 1, data);
		case 0x4002: WritePulse(mPulse1, 2, data);
		case 0x4003: WritePulse(mPulse1, 3, data);
		case 0x4004: WritePulse(mPulse2, 0, data);
		case 0x4005: WritePulse(mPulse2, 1, data);
		case 0x4006: WritePulse(mPulse2, 2, data);
		case 0x4007: WritePulse(mPulse2, 3, data);

		case 0x4008:
			mTriangle.mLinearLength = (uint8)(data & 0x7f);
			mTriangle.mLength.SetHalt(mFrame.LengthClocking(), (data & 0x80) != 0);

		case 0x400a:
			mTriangle.mPeriod = (mTriangle.mPeriod & 0x700) | data;

		case 0x400b:
			mTriangle.mPeriod = (mTriangle.mPeriod & 0x0ff) | ((uint32)(data & 7) << 8);
			mTriangle.mReloadLinear = true;
			mTriangle.mLength.SetCounter(mFrame.LengthClocking(), (uint8)(data >> 3));

		case 0x400c:
			mNoise.mEnvelope.mSpeed = (uint8)(data & 0xf);
			mNoise.mEnvelope.mUseSpeedAsVolume = (data & 0x10) != 0;
			mNoise.mLength.SetHalt(mFrame.LengthClocking(), (data & 0x20) != 0);
			mNoise.mEnvelope.mLoopMode = (data & 0x20) != 0;

		case 0x400e:
			mNoise.mPeriod = (uint8)(data & 0xf);
			mNoise.mShortMode = (data & 0x80) != 0;

		case 0x400f:
			mNoise.mEnvelope.mReloadDecay = true;
			mNoise.mLength.SetCounter(mFrame.LengthClocking(), (uint8)(data >> 3));

		case 0x4010:
			mDmc.mPeriod = (uint8)(data & 0xf);
			mDmc.mLoopMode = (data & 0x40) != 0;
			mDmc.mIrqEnable = (data & 0x80) != 0;

			mDmc.mIrqPending = mDmc.mIrqPending && mDmc.mIrqEnable && !mDmc.mLoopMode;
			SetIRQ();

		case 0x4011:
			mDmc.DacLatch = (uint8)(data & 0x7f);

		case 0x4012:
			mDmc.mAddressLatch = data;

		case 0x4013:
			mDmc.mLengthLatch = data;

		case 0x4015:
			mPulse1.mLength.SetEnable((data & 0x01) != 0);
			mPulse2.mLength.SetEnable((data & 0x02) != 0);
			mTriangle.mLength.SetEnable((data & 0x04) != 0);
			mNoise.mLength.SetEnable((data & 0x08) != 0);
			if ((data & 0x10) == 0) mDmc.Stop();
			if ((data & 0x10) != 0) mDmc.Start();

			mDmc.mIrqPending = false;
			SetIRQ();

		case 0x4017:
			mFrame.Write(data);
		}
	}

	public void ClockQuarterFrame()
	{
		mPulse1.mEnvelope.Clock();
		mPulse2.mEnvelope.Clock();
		mTriangle.ClockLinearLength();
		mNoise.mEnvelope.Clock();
	}

	public void ClockHalfFrame()
	{
		mPulse1.mLength.Main();
		mPulse1.mSweep.Clock(0);
		mPulse2.mLength.Main();
		mPulse2.mSweep.Clock(1);
		mTriangle.mLength.Main();
		mNoise.mLength.Main();

		mPulse1.mEnvelope.Clock();
		mPulse2.mEnvelope.Clock();
		mTriangle.ClockLinearLength();
		mNoise.mEnvelope.Clock();
	}
}
