// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
// Port of ares/sfc/smp and ares/sfc/dsp (Sony CXP1100Q-1 S-SMP, CXD1222Q-1 S-DSP).
using System;

namespace BeefEmu.SFC;

class SmpTimer
{
	public uint32 mFrequency;
	public uint32 mStage0, mStage1, mStage2, mStage3; // n8 n8 n8 n4
	public bool mLine, mEnable;
	public uint32 mTarget;
	Smp mSmp;

	public this(Smp smp, uint32 frequency) { mSmp = smp; mFrequency = frequency; }

	public void Reset() { mStage0 = 0; mStage1 = 0; mStage2 = 0; mStage3 = 0; mLine = false; mEnable = false; mTarget = 0; }

	public void Step(uint32 clocks)
	{
		// stage 0 increment
		mStage0 = (mStage0 + clocks) & 0xff;
		if (mStage0 < mFrequency) return;
		mStage0 -= mFrequency;

		// stage 1 increment
		mStage1 = (mStage1 ^ 1) & 0xff;
		SynchronizeStage1();
	}

	public void SynchronizeStage1()
	{
		bool level = (mStage1 & 1) != 0;
		if (!mSmp.mTimersEnable) level = false;
		if (mSmp.mTimersDisable) level = false;
		bool lowered = mLine && !level;
		mLine = level;
		if (!lowered) return; // only pulse on 1->0 transition

		// stage 2 increment
		if (!mEnable) return;
		mStage2 = (mStage2 + 1) & 0xff;
		if (mStage2 != mTarget) return;

		// stage 3 increment
		mStage2 = 0;
		mStage3 = (mStage3 + 1) & 0xf;
	}
}

class Smp : Spc700, IThreadMain
{
	public static readonly uint8[64] IplRom = .(
		0xcd, 0xef, 0xbd, 0xe8, 0x00, 0xc6, 0x1d, 0xd0, 0xfc, 0x8f, 0xaa, 0xf4, 0x8f, 0xbb, 0xf5, 0x78,
		0xcc, 0xf4, 0xd0, 0xfb, 0x2f, 0x19, 0xeb, 0xf4, 0xd0, 0xfc, 0x7e, 0xf4, 0xd0, 0x0b, 0xe4, 0xf5,
		0xcb, 0xf4, 0xd7, 0x00, 0xfc, 0xd0, 0xf3, 0xab, 0x01, 0x10, 0xef, 0x7e, 0xf4, 0x10, 0xeb, 0xba,
		0xf6, 0xda, 0x00, 0xba, 0xf4, 0xc4, 0xf4, 0xdd, 0x5d, 0xd0, 0xdb, 0x1f, 0x00, 0x00, 0xc0, 0xff);

	Sfc mSys;
	public Thread mThread;

	// IO
	public uint32 mClockCounter, mDspCounter;
	public uint32 mApu0, mApu1, mApu2, mApu3; // external
	public bool mTimersDisable;
	public bool mRamWritable = true;
	public bool mRamDisable;
	public bool mTimersEnable = true;
	public uint32 mExternalWaitStates, mInternalWaitStates;
	public bool mIplromEnable = true;
	public uint32 mDspAddress;
	public uint32 mCpu0, mCpu1, mCpu2, mCpu3;
	public uint32 mAux4, mAux5;

	public SmpTimer mTimer0, mTimer1, mTimer2;

	public this(Sfc sys)
	{
		mSys = sys;
		mThread = new Thread(sys.mSched, this);
		mTimer0 = new SmpTimer(this, 128);
		mTimer1 = new SmpTimer(this, 128);
		mTimer2 = new SmpTimer(this, 16);
	}

	public ~this()
	{
		delete mThread;
		delete mTimer0;
		delete mTimer1;
		delete mTimer2;
	}

	public override bool Synchronizing() => false;

	public void Main()
	{
		if (Wait) { InstructionWait(); return; }
		if (Stop) { InstructionStop(); return; }
		Instruction();
	}

	public void Power(bool reset)
	{
		PowerCore();
		mThread.Create(mSys.mApuFrequency / 12.0);

		PC = (uint32)IplRom[62] | ((uint32)IplRom[63] << 8);

		mClockCounter = 0; mDspCounter = 0;
		mApu0 = 0; mApu1 = 0; mApu2 = 0; mApu3 = 0;
		mTimersDisable = false; mRamWritable = true; mRamDisable = false; mTimersEnable = true;
		mExternalWaitStates = 0; mInternalWaitStates = 0;
		mIplromEnable = true;
		mDspAddress = 0;
		mCpu0 = 0; mCpu1 = 0; mCpu2 = 0; mCpu3 = 0;
		mAux4 = 0; mAux5 = 0;
		mTimer0.Reset(); mTimer1.Reset(); mTimer2.Reset();
	}

	// ---- io.cpp ----
	public uint8 PortRead(uint32 port)
	{
		switch (port & 3)
		{
		case 0: return (uint8)mCpu0;
		case 1: return (uint8)mCpu1;
		case 2: return (uint8)mCpu2;
		default: return (uint8)mCpu3;
		}
	}

	public void PortWrite(uint32 port, uint8 data)
	{
		switch (port & 3)
		{
		case 0: mApu0 = data;
		case 1: mApu1 = data;
		case 2: mApu2 = data;
		default: mApu3 = data;
		}
	}

	uint8 ReadIO(uint32 address)
	{
		uint32 data = 0;
		switch (address)
		{
		case 0xf0: return 0x00; // TEST (write-only register)
		case 0xf1: return 0x00; // CONTROL (write-only register)
		case 0xf2: return (uint8)mDspAddress; // DSPADDR
		case 0xf3: return mSys.mDsp.Read(mDspAddress & 0x7f); // DSPDATA: 0x80-0xff are read-only mirrors of 0x00-0x7f
		case 0xf4: mThread.Synchronize(mSys.mCpu.mThread); return (uint8)mApu0;
		case 0xf5: mThread.Synchronize(mSys.mCpu.mThread); return (uint8)mApu1;
		case 0xf6: mThread.Synchronize(mSys.mCpu.mThread); return (uint8)mApu2;
		case 0xf7: mThread.Synchronize(mSys.mCpu.mThread); return (uint8)mApu3;
		case 0xf8: return (uint8)mAux4;
		case 0xf9: return (uint8)mAux5;
		case 0xfa, 0xfb, 0xfc: return 0x00; // T0TARGET..T2TARGET (write-only registers)
		case 0xfd: data = mTimer0.mStage3; mTimer0.mStage3 = 0; return (uint8)data;
		case 0xfe: data = mTimer1.mStage3; mTimer1.mStage3 = 0; return (uint8)data;
		case 0xff: data = mTimer2.mStage3; mTimer2.mStage3 = 0; return (uint8)data;
		}
		return (uint8)data;
	}

	void WriteIO(uint32 address, uint8 dataIn)
	{
		uint32 data = dataIn;
		switch (address)
		{
		case 0xf0: // TEST
			if (PF) break; // writes only valid when P flag is clear

			mTimersDisable = (data & 1) != 0;
			mRamWritable = (data & 2) != 0;
			mRamDisable = (data & 4) != 0;
			mTimersEnable = (data & 8) != 0;
			mExternalWaitStates = (data >> 4) & 3;
			mInternalWaitStates = (data >> 6) & 3;

			mTimer0.SynchronizeStage1();
			mTimer1.SynchronizeStage1();
			mTimer2.SynchronizeStage1();

		case 0xf1: // CONTROL
			{
				// 0->1 transistion resets timers
				bool v0 = (data & 1) != 0;
				if (!mTimer0.mEnable && v0) { mTimer0.mStage2 = 0; mTimer0.mStage3 = 0; }
				mTimer0.mEnable = v0;

				bool v1 = (data & 2) != 0;
				if (!mTimer1.mEnable && v1) { mTimer1.mStage2 = 0; mTimer1.mStage3 = 0; }
				mTimer1.mEnable = v1;

				// ares: `if(!timer2.enable.raise(data.bit(2)))` (sic)
				bool v2 = (data & 4) != 0;
				bool raised2 = !mTimer2.mEnable && v2;
				mTimer2.mEnable = v2;
				if (!raised2) { mTimer2.mStage2 = 0; mTimer2.mStage3 = 0; }

				if ((data & 0x10) != 0)
				{
					mThread.Synchronize(mSys.mCpu.mThread);
					mApu0 = 0; mApu1 = 0;
				}

				if ((data & 0x20) != 0)
				{
					mThread.Synchronize(mSys.mCpu.mThread);
					mApu2 = 0; mApu3 = 0;
				}

				mIplromEnable = (data & 0x80) != 0;
			}
		case 0xf2: mDspAddress = data; // DSPADDR
		case 0xf3: // DSPDATA
			if ((mDspAddress & 0x80) != 0) break; // 0x80-0xff are read-only mirrors of 0x00-0x7f
			mSys.mDsp.Write(mDspAddress & 0x7f, (uint8)data);
		case 0xf4: mThread.Synchronize(mSys.mCpu.mThread); mCpu0 = data;
		case 0xf5: mThread.Synchronize(mSys.mCpu.mThread); mCpu1 = data;
		case 0xf6: mThread.Synchronize(mSys.mCpu.mThread); mCpu2 = data;
		case 0xf7: mThread.Synchronize(mSys.mCpu.mThread); mCpu3 = data;
		case 0xf8: mAux4 = data;
		case 0xf9: mAux5 = data;
		case 0xfa: mTimer0.mTarget = data;
		case 0xfb: mTimer1.mTarget = data;
		case 0xfc: mTimer2.mTarget = data;
		default: break; // T0OUT..T2OUT (read-only registers)
		}
	}

	// ---- memory.cpp ----
	[Inline] uint8 ReadRAM(uint32 address)
	{
		if (address >= 0xffc0 && mIplromEnable) return IplRom[address & 0x3f];
		if (mRamDisable) return 0x5a; // 0xff on mini-SNES
		return mSys.mDsp.mApuRam[address];
	}

	[Inline] void WriteRAM(uint32 address, uint8 data)
	{
		// writes to $ffc0-$ffff always go to apuram, even if the iplrom is enabled
		if (mRamWritable && !mRamDisable) mSys.mDsp.mApuRam[address] = data;
	}

	public override void Idle()
	{
		WaitCycles(false, false, 0);
	}

	public override uint8 Read(uint32 addressIn)
	{
		uint32 address = addressIn & 0xffff;
		if ((address & 0xfffc) == 0x00f4)
		{
			// reads from $00f4-$00f7 require more time than internal reads
			WaitCycles(true, true, address);
			uint8 data = ReadRAM(address);
			if ((address & 0xfff0) == 0x00f0) data = ReadIO(address);
			WaitCycles(true, true, address);
			return data;
		}
		else
		{
			WaitCycles(false, true, address);
			uint8 data = ReadRAM(address);
			if ((address & 0xfff0) == 0x00f0) data = ReadIO(address);
			return data;
		}
	}

	public override void Write(uint32 addressIn, uint8 data)
	{
		uint32 address = addressIn & 0xffff;
		WaitCycles(false, true, address);
		WriteRAM(address, data); // even IO writes affect underlying RAM
		if ((address & 0xfff0) == 0x00f0) WriteIO(address, data);
	}

	// ---- timing.cpp ----
	// DSP clock (~24576khz) / 12 (~2048khz) is fed into the SMP; the wait states value is really a clock divider of
	// {2, 4, 8, 16}; dividers 8 and 16 are glitchy on hardware (10 and 20 clocks per opcode cycle).
	static readonly uint32[4] cWaitStates = .(2, 4, 10, 20);
	static readonly uint32[4] tWaitStates = .(2, 4, 8, 16);

	void WaitCycles(bool halve, bool hasAddress, uint32 address)
	{
		uint32 waitStates = mExternalWaitStates;
		if (!hasAddress) waitStates = mInternalWaitStates; // idle cycles
		else if ((address & 0xfff0) == 0x00f0) waitStates = mInternalWaitStates; // IO registers
		else if (address >= 0xffc0 && mIplromEnable) waitStates = mInternalWaitStates; // IPLROM

		int sh = halve ? 1 : 0;
		StepClocks(cWaitStates[waitStates] >> sh);
		StepTimers(tWaitStates[waitStates] >> sh);
	}

	void StepClocks(uint32 clocks)
	{
		mThread.Step(clocks);
		mThread.Synchronize(mSys.mCpu.mThread);
		mThread.Synchronize(mSys.mDsp.mThread);
	}

	void StepTimers(uint32 clocks)
	{
		mTimer0.Step(clocks);
		mTimer1.Step(clocks);
		mTimer2.Step(clocks);
	}
}

class DspVoice
{
	public uint32 mIndex; // n7: voice channel register index
	public int32[2] mVolume; // i8
	public uint32 mPitch; // n14
	public uint32 mSource, mAdsr0, mAdsr1, mGain, mEnvx; // n8
	public bool mKeyon, mKeyoff, mModulate, mNoise, mEcho, mEnd;
	public int16[12] mBuffer;
	public uint32 mBufferOffset; // n4
	public uint32 mGaussianOffset; // n16
	public uint32 mBrrAddress; // n16
	public uint32 mBrrOffset = 1; // n4
	public uint32 mKeyonDelay; // n3
	public uint32 mEnvelopeMode; // n2
	public uint32 mEnvelope; // n11
	public int32 mEnvelopeInt;
	public bool mKeylatch, mKeyonL, mKeyoffL, mModulateL, mNoiseL, mEchoL, mEndL, mLooped;

	public void Reset(uint32 index)
	{
		mIndex = index;
		mVolume[0] = 0; mVolume[1] = 0;
		mPitch = 0; mSource = 0; mAdsr0 = 0; mAdsr1 = 0; mGain = 0; mEnvx = 0;
		mKeyon = false; mKeyoff = false; mModulate = false; mNoise = false; mEcho = false; mEnd = false;
		for (int i < 12) mBuffer[i] = 0;
		mBufferOffset = 0; mGaussianOffset = 0; mBrrAddress = 0; mBrrOffset = 1; mKeyonDelay = 0;
		mEnvelopeMode = 0; mEnvelope = 0; mEnvelopeInt = 0;
		mKeylatch = false; mKeyonL = false; mKeyoffL = false; mModulateL = false; mNoiseL = false; mEchoL = false; mEndL = false; mLooped = false;
	}
}

class Dsp : IThreadMain
{
	const uint32 Release = 0, Attack = 1, Decay = 2, Sustain = 3;

	static readonly uint16[32] CounterRate = .(
		0, 2048, 1536, 1280, 1024, 768, 640, 512, 384, 320, 256, 192, 160, 128, 96,
		80, 64, 48, 40, 32, 24, 20, 16, 12, 10, 8, 6, 5, 4, 3, 2, 1);
	static readonly uint16[32] CounterOffset = .(
		0, 0, 1040, 536, 0, 1040, 536, 0, 1040, 536, 0, 1040, 536, 0, 1040,
		536, 0, 1040, 536, 0, 1040, 536, 0, 1040, 536, 0, 1040, 536, 0, 1040, 0, 0);

	Sfc mSys;
	public Thread mThread;
	public uint8* mApuRam;     // 64 KiB
	public uint8[128] mRegisters;
	public DspVoice[8] mVoice;

	// clock
	uint32 mClockCounter; // n15
	bool mClockSample = true;

	// mainvol
	bool mMvReset = true, mMvMute = true;
	int32[2] mMvVolume;
	int32[2] mMvOutput;

	// echo
	int32 mEchoFeedback;
	int32[2] mEchoVolume;
	int32[8] mEchoFir;
	int32[16] mEchoHistory; // [2][8]
	uint32 mEchoPage, mEchoDelay;
	bool mEchoReadonly = true;
	int32[2] mEchoInput, mEchoOutput;
	uint32 mEchoPageL;
	bool mEchoReadonlyL;
	uint32 mEchoAddress, mEchoOffset, mEchoLength; // n16
	uint32 mEchoHistoryOffset; // n3

	// noise
	uint32 mNoiseFrequency; // n5
	uint32 mNoiseLfsr = 0x4000;

	// brr
	uint32 mBrrBank, mBrrBankL, mBrrSource, mBrrAddress, mBrrNextAddress, mBrrHeader, mBrrByte;

	// latch
	uint32 mLatchAdsr0, mLatchEnvx, mLatchOutx;
	uint32 mLatchPitch; // n15
	int32 mLatchOutput; // i16

	int16[512] mGaussian;

	// audio output: stereo float frames at 32040 Hz
	public float[] mAudio = new float[65536] ~ delete _;
	public int mAudioWrite, mAudioRead;
	public const double kOutRate = 32040.0;

	public this(Sfc sys)
	{
		mSys = sys;
		mThread = new Thread(sys.mSched, this);
		mApuRam = new uint8[65536]*;
		for (int i < 8) mVoice[i] = new DspVoice();
	}

	public ~this()
	{
		delete mThread;
		delete mApuRam;
		for (int i < 8) delete mVoice[i];
	}

	static int32 SClamp16(int32 x) => x < -32768 ? -32768 : (x > 32767 ? 32767 : x);
	static int32 I16(int32 x) => (int32)(int16)x;
	static int32 I17(int32 x) => (x << 15) >> 15;
	static int32 I8(uint32 x) => (int32)(int8)x;

	public bool Mute => mMvMute;

	public uint8 Read(uint32 address) => mRegisters[address & 0x7f];

	public void Write(uint32 addressIn, uint8 dataIn)
	{
		uint32 address = addressIn & 0x7f;
		uint32 data = dataIn;
		mRegisters[address] = dataIn;

		switch (address)
		{
		case 0x0c: mMvVolume[0] = I8(data); // MVOLL
		case 0x1c: mMvVolume[1] = I8(data); // MVOLR
		case 0x2c: mEchoVolume[0] = I8(data); // EVOLL
		case 0x3c: mEchoVolume[1] = I8(data); // EVOLR
		case 0x4c: // KON
			for (int n < 8) mVoice[n].mKeyon = ((data >> n) & 1) != 0;
			for (int n < 8) mVoice[n].mKeylatch = ((data >> n) & 1) != 0;
		case 0x5c: // KOFF
			for (int n < 8) mVoice[n].mKeyoff = ((data >> n) & 1) != 0;
		case 0x6c: // FLG
			mNoiseFrequency = data & 0x1f;
			mEchoReadonly = (data & 0x20) != 0;
			mMvMute = (data & 0x40) != 0;
			mMvReset = (data & 0x80) != 0;
		case 0x7c: // ENDX
			for (int n < 8) mVoice[n].mEndL = false;
			mRegisters[0x7c] = 0; // always cleared, regardless of data written
		case 0x0d: mEchoFeedback = I8(data); // EFB
		case 0x2d: // PMON
			for (int n < 8) mVoice[n].mModulate = ((data >> n) & 1) != 0;
			mVoice[0].mModulate = false; // voice 0 does not support modulation
		case 0x3d: // NON
			for (int n < 8) mVoice[n].mNoise = ((data >> n) & 1) != 0;
		case 0x4d: // EON
			for (int n < 8) mVoice[n].mEcho = ((data >> n) & 1) != 0;
		case 0x5d: mBrrBank = data; // DIR
		case 0x6d: mEchoPage = data; // ESA
		case 0x7d: mEchoDelay = data & 0xf; // EDL
		default: break;
		}

		int n = (int)((address >> 4) & 7);
		switch (address & 0xf)
		{
		case 0x00: mVoice[n].mVolume[0] = I8(data); // VxVOLL
		case 0x01: mVoice[n].mVolume[1] = I8(data); // VxVOLR
		case 0x02: mVoice[n].mPitch = (mVoice[n].mPitch & 0x3f00) | (data & 0xff); // VxPITCHL
		case 0x03: mVoice[n].mPitch = (mVoice[n].mPitch & 0x00ff) | ((data & 0x3f) << 8); // VxPITCHH
		case 0x04: mVoice[n].mSource = data; // VxSRCN
		case 0x05: mVoice[n].mAdsr0 = data; // VxADSR0
		case 0x06: mVoice[n].mAdsr1 = data; // VxADSR1
		case 0x07: mVoice[n].mGain = data; // VxGAIN
		case 0x08: mLatchEnvx = data; // VxENVX
		case 0x09: mLatchOutx = data; // VxOUTX
		case 0x0f: mEchoFir[n] = I8(data); // FIRx
		default: break;
		}
	}

	public void Power(bool reset)
	{
		mThread.Create(mSys.mApuFrequency);

		if (!reset)
		{
			uint32 seed = 0x2545f491;
			for (int i < 65536) { seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5; mApuRam[i] = (uint8)seed; }
			for (int i < 128) { seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5; mRegisters[i] = (uint8)seed; }
		}

		mClockCounter = 0; mClockSample = true;
		mMvReset = true; mMvMute = true; mMvVolume[0] = 0; mMvVolume[1] = 0; mMvOutput[0] = 0; mMvOutput[1] = 0;
		mEchoFeedback = 0; mEchoVolume[0] = 0; mEchoVolume[1] = 0;
		for (int i < 8) mEchoFir[i] = 0;
		for (int i < 16) mEchoHistory[i] = 0;
		mEchoPage = 0; mEchoDelay = 0; mEchoReadonly = true;
		mEchoInput[0] = 0; mEchoInput[1] = 0; mEchoOutput[0] = 0; mEchoOutput[1] = 0;
		mEchoPageL = 0; mEchoReadonlyL = false; mEchoAddress = 0; mEchoOffset = 0; mEchoLength = 0; mEchoHistoryOffset = 0;
		mNoiseFrequency = 0; mNoiseLfsr = 0x4000;
		mBrrBank = 0; mBrrBankL = 0; mBrrSource = 0; mBrrAddress = 0; mBrrNextAddress = 0; mBrrHeader = 0; mBrrByte = 0;
		mLatchAdsr0 = 0; mLatchEnvx = 0; mLatchOutx = 0; mLatchPitch = 0; mLatchOutput = 0;
		for (int n < 8) mVoice[n].Reset((uint32)n << 4);

		GaussianConstructTable();
	}

	// ---- gaussian.cpp ----
	void GaussianConstructTable()
	{
		double[512] table = ?;
		for (int n < 512)
		{
			double k = 0.5 + n;
			double s = Math.Sin(Math.PI_d * k * 1.280 / 1024);
			double t = (Math.Cos(Math.PI_d * k * 2.000 / 1023) - 1) * 0.50;
			double u = (Math.Cos(Math.PI_d * k * 4.000 / 1023) - 1) * 0.08;
			double r = s * (t + u + 1.0) / k;
			table[511 - n] = r;
		}
		for (int phase < 128)
		{
			double sum = 0.0;
			sum += table[phase + 0];
			sum += table[phase + 256];
			sum += table[511 - phase];
			sum += table[255 - phase];
			double scale = 2048.0 / sum;
			mGaussian[phase + 0] = (int16)(table[phase + 0] * scale + 0.5);
			mGaussian[phase + 256] = (int16)(table[phase + 256] * scale + 0.5);
			mGaussian[511 - phase] = (int16)(table[511 - phase] * scale + 0.5);
			mGaussian[255 - phase] = (int16)(table[255 - phase] * scale + 0.5);
		}
	}

	int32 GaussianInterpolate(DspVoice v)
	{
		// make pointers into gaussian table based on fractional position between samples
		uint32 offset = (v.mGaussianOffset >> 4) & 0xff;
		int forward = 255 - (int)offset;
		int reverse = (int)offset; // mirror left half of gaussian table

		offset = (v.mBufferOffset + (v.mGaussianOffset >> 12)) % 12;
		int32 output;
		output = ((int32)mGaussian[forward + 0] * (int32)v.mBuffer[offset]) >> 11; if (++offset >= 12) offset = 0;
		output += ((int32)mGaussian[forward + 256] * (int32)v.mBuffer[offset]) >> 11; if (++offset >= 12) offset = 0;
		output += ((int32)mGaussian[reverse + 256] * (int32)v.mBuffer[offset]) >> 11; if (++offset >= 12) offset = 0;
		output = I16(output);
		output += ((int32)mGaussian[reverse + 0] * (int32)v.mBuffer[offset]) >> 11;
		return SClamp16(output) & ~1;
	}

	// ---- counter.cpp ----
	void CounterTick()
	{
		if (mClockCounter == 0) mClockCounter = 2048 * 5 * 3; // 30720 (0x7800)
		mClockCounter--;
	}

	bool CounterPoll(uint32 rate)
	{
		if (rate == 0) return false;
		return (mClockCounter + CounterOffset[rate]) % CounterRate[rate] == 0;
	}

	// ---- envelope.cpp ----
	void EnvelopeRun(DspVoice v)
	{
		int32 envelope = (int32)v.mEnvelope;

		if (v.mEnvelopeMode == Release) // 60%
		{
			envelope -= 0x8;
			if (envelope < 0) envelope = 0;
			v.mEnvelope = (uint32)envelope & 0x7ff;
			return;
		}

		int32 rate;
		int32 envelopeData = (int32)v.mAdsr1;
		if ((mLatchAdsr0 & 0x80) != 0) // 99% ADSR
		{
			if (v.mEnvelopeMode >= Decay) // 99%
			{
				envelope--;
				envelope -= envelope >> 8;
				rate = envelopeData & 0x1f;
				if (v.mEnvelopeMode == Decay) // 1%
				{
					rate = (int32)((mLatchAdsr0 >> 4) & 7) * 2 + 16;
				}
			}
			else // env_attack
			{
				rate = (int32)(mLatchAdsr0 & 15) * 2 + 1;
				envelope += rate < 31 ? 0x20 : 0x400;
			}
		}
		else // GAIN
		{
			envelopeData = (int32)v.mGain;
			int32 mode = envelopeData >> 5;
			if (mode < 4) // direct
			{
				envelope = envelopeData << 4;
				rate = 31;
			}
			else
			{
				rate = envelopeData & 0x1f;
				if (mode == 4) // 4: linear decrease
				{
					envelope -= 0x20;
				}
				else if (mode < 6) // 5: exponential decrease
				{
					envelope--;
					envelope -= envelope >> 8;
				}
				else // 6, 7: linear increase
				{
					envelope += 0x20;
					if (mode > 6 && (uint32)v.mEnvelopeInt >= 0x600)
					{
						envelope += 0x8 - 0x20; // 7: two-slope linear increase
					}
				}
			}
		}

		// sustain level
		if ((envelope >> 8) == (envelopeData >> 5) && v.mEnvelopeMode == Decay)
		{
			v.mEnvelopeMode = Sustain;
		}
		v.mEnvelopeInt = envelope;

		// u32 cast because linear decrease underflowing also triggers this
		if ((uint32)envelope > 0x7ff)
		{
			envelope = (envelope < 0 ? 0 : 0x7ff);
			if (v.mEnvelopeMode == Attack) v.mEnvelopeMode = Decay;
		}

		if (CounterPoll((uint32)rate)) v.mEnvelope = (uint32)envelope & 0x7ff;
	}

	// ---- brr.cpp ----
	void BrrDecode(DspVoice v)
	{
		// brr._byte = apuram[v.brrAddress + v.brrOffset] cached from previous clock cycle
		int32 nybbles = (int32)((mBrrByte << 8) | mApuRam[(v.mBrrAddress + v.mBrrOffset + 1) & 0xffff]);

		int32 filter = (int32)((mBrrHeader >> 2) & 3);
		int32 scale = (int32)((mBrrHeader >> 4) & 15);

		// decode four samples
		for (int n < 4)
		{
			// bits 12-15 = current nybble; sign extend, then shift right to 4-bit precision
			int32 s = (int32)(int16)nybbles >> 12;
			nybbles <<= 4; // slide nybble so that on next loop iteration, bits 12-15 = current nybble

			if (scale <= 12)
			{
				s <<= scale;
				s >>= 1;
			}
			else
			{
				s &= ~0x7ff;
			}

			// apply IIR filter (2 is the most commonly used)
			int32 offset = (int32)v.mBufferOffset;
			if (--offset < 0) offset = 11;
			int32 p1 = v.mBuffer[offset];
			if (--offset < 0) offset = 11;
			int32 p2 = (int32)v.mBuffer[offset] >> 1;

			switch (filter)
			{
			case 0: break;
			case 1:
				// s += p1 * 0.46875
				s += p1 >> 1;
				s += (-p1) >> 5;
			case 2:
				// s += p1 * 0.953125 - p2 * 0.46875
				s += p1;
				s -= p2;
				s += p2 >> 4;
				s += (p1 * -3) >> 6;
			case 3:
				// s += p1 * 0.8984375 - p2 * 0.40625
				s += p1;
				s -= p2;
				s += (p1 * -13) >> 7;
				s += (p2 * 3) >> 4;
			}

			// adjust and write sample (mirror the written sample for wrapping)
			s = SClamp16(s);
			s = I16(s << 1);
			v.mBuffer[v.mBufferOffset] = (int16)s;
			if (++v.mBufferOffset >= 12) v.mBufferOffset = 0;
		}
	}

	// ---- misc.cpp ----
	void Misc27()
	{
		for (int i < 8) mVoice[i].mModulateL = mVoice[i].mModulate;
	}

	void Misc28()
	{
		for (int i < 8) { mVoice[i].mNoiseL = mVoice[i].mNoise; mVoice[i].mEchoL = mVoice[i].mEcho; }
		mBrrBankL = mBrrBank;
	}

	void Misc29()
	{
		mClockSample = !mClockSample;
		if (mClockSample) // clears KON 63 clocks after it was last read
		{
			for (int i < 8) mVoice[i].mKeylatch = mVoice[i].mKeylatch && !mVoice[i].mKeyonL;
		}
	}

	void Misc30()
	{
		if (mClockSample)
		{
			for (int i < 8) { mVoice[i].mKeyonL = mVoice[i].mKeylatch; mVoice[i].mKeyoffL = mVoice[i].mKeyoff; }
		}

		CounterTick();

		// noise
		if (CounterPoll(mNoiseFrequency))
		{
			uint32 feedback = (mNoiseLfsr << 13) ^ (mNoiseLfsr << 14);
			mNoiseLfsr = (feedback & 0x4000) | (mNoiseLfsr >> 1);
		}
	}

	// ---- voice.cpp ----
	void VoiceOutput(DspVoice v, int channel)
	{
		// apply left/right volume
		int32 amp = (mLatchOutput * v.mVolume[channel]) >> 7;

		// add to output total
		mMvOutput[channel] += amp;
		mMvOutput[channel] = SClamp16(mMvOutput[channel]);

		// optionally add to echo total
		if (v.mEchoL)
		{
			mEchoOutput[channel] += amp;
			mEchoOutput[channel] = SClamp16(mEchoOutput[channel]);
		}
	}

	void Voice1(DspVoice v)
	{
		mBrrAddress = ((mBrrBankL << 8) + (mBrrSource << 2)) & 0xffff;
		mBrrSource = v.mSource;
	}

	void Voice2(DspVoice v)
	{
		// read sample pointer (ignored if not needed)
		uint32 address = mBrrAddress;
		if (v.mKeyonDelay == 0) address += 2;
		address &= 0xffff;
		uint32 lo = mApuRam[address];
		address = (address + 1) & 0xffff;
		uint32 hi = mApuRam[address];
		mBrrNextAddress = lo | (hi << 8);
		mLatchAdsr0 = v.mAdsr0;

		// read pitch, spread over two clocks
		mLatchPitch = v.mPitch & 0xff;
	}

	void Voice3(DspVoice v)
	{
		Voice3a(v);
		Voice3b(v);
		Voice3c(v);
	}

	void Voice3a(DspVoice v)
	{
		mLatchPitch |= v.mPitch & ~0xffU;
		mLatchPitch &= 0x7fff;
	}

	void Voice3b(DspVoice v)
	{
		mBrrByte = mApuRam[(v.mBrrAddress + v.mBrrOffset) & 0xffff];
		mBrrHeader = mApuRam[v.mBrrAddress & 0xffff];
	}

	void Voice3c(DspVoice v)
	{
		// pitch modulation using previous voice's output
		if (v.mModulateL)
		{
			mLatchPitch = (uint32)((int32)mLatchPitch + (((mLatchOutput >> 5) * (int32)mLatchPitch) >> 10)) & 0x7fff;
		}

		if (v.mKeyonDelay != 0)
		{
			// get ready to start BRR decoding on next sample
			if (v.mKeyonDelay == 5)
			{
				v.mBrrAddress = mBrrNextAddress;
				v.mBrrOffset = 1;
				v.mBufferOffset = 0;
				mBrrHeader = 0; // header is ignored on this sample
			}

			// envelope is never run during KON
			v.mEnvelope = 0;
			v.mEnvelopeInt = 0;

			// disable BRR decoding until last three samples
			v.mGaussianOffset = 0;
			v.mKeyonDelay = (v.mKeyonDelay - 1) & 7;
			if ((v.mKeyonDelay & 3) != 0) v.mGaussianOffset = 0x4000;

			// pitch is never added during KON
			mLatchPitch = 0;
		}

		// gaussian interpolation
		int32 output = GaussianInterpolate(v);

		// noise
		if (v.mNoiseL)
		{
			output = I16((int32)(mNoiseLfsr << 1));
		}

		// apply envelope
		mLatchOutput = I16(((output * (int32)v.mEnvelope) >> 11) & ~1);
		v.mEnvx = (v.mEnvelope >> 4) & 0xff;

		// immediate silence due to end of sample or soft reset
		if (mMvReset || (mBrrHeader & 3) == 1)
		{
			v.mEnvelopeMode = Release;
			v.mEnvelope = 0;
		}

		if (mClockSample)
		{
			// KOFF
			if (v.mKeyoffL)
			{
				v.mEnvelopeMode = Release;
			}

			// KON
			if (v.mKeyonL)
			{
				v.mKeyonDelay = 5;
				v.mEnvelopeMode = Attack;
			}
		}

		// run envelope for next sample
		if (v.mKeyonDelay == 0) EnvelopeRun(v);
	}

	void Voice4(DspVoice v)
	{
		// decode BRR
		v.mLooped = false;
		if (v.mGaussianOffset >= 0x4000)
		{
			BrrDecode(v);
			v.mBrrOffset += 2;
			if (v.mBrrOffset >= 9)
			{
				// start decoding next BRR block
				v.mBrrAddress = (v.mBrrAddress + 9) & 0xffff;
				if ((mBrrHeader & 1) != 0)
				{
					v.mBrrAddress = mBrrNextAddress;
					v.mLooped = true;
				}
				v.mBrrOffset = 1;
			}
		}

		// apply pitch
		v.mGaussianOffset = ((v.mGaussianOffset & 0x3fff) + mLatchPitch) & 0xffff;

		// keep from getting too far ahead (when using pitch modulation)
		if (v.mGaussianOffset > 0x7fff) v.mGaussianOffset = 0x7fff;

		// output left
		VoiceOutput(v, 0);
	}

	void Voice5(DspVoice v)
	{
		// output right
		VoiceOutput(v, 1);

		// ENDX, OUTX, ENVX won't update if you wrote to them 1-2 clocks earlier
		v.mEndL = v.mEndL || v.mLooped;

		// clear bit in ENDX if KON just began
		if (v.mKeyonDelay == 5) v.mEndL = false;
	}

	void Voice6(DspVoice v)
	{
		mLatchOutx = (uint32)(mLatchOutput >> 8) & 0xff;
	}

	void Voice7(DspVoice v)
	{
		uint32 endx = 0;
		for (int n < 8) if (mVoice[n].mEndL) endx |= 1U << n;
		mRegisters[0x7c] = (uint8)endx;
		mLatchEnvx = v.mEnvx;
	}

	void Voice8(DspVoice v)
	{
		mRegisters[(v.mIndex | 0x09) & 0x7f] = (uint8)mLatchOutx;
	}

	void Voice9(DspVoice v)
	{
		mRegisters[(v.mIndex | 0x08) & 0x7f] = (uint8)mLatchEnvx;
	}

	// ---- echo.cpp ----
	int32 CalculateFIR(int channel, int index)
	{
		int32 sample = mEchoHistory[channel * 8 + (int)((mEchoHistoryOffset + (uint32)index + 1) & 7)];
		return (sample * mEchoFir[index]) >> 6;
	}

	int32 EchoOutput(int channel)
	{
		int32 mainvolOutput = I16((mMvOutput[channel] * mMvVolume[channel]) >> 7);
		int32 echoOutput = I16((mEchoInput[channel] * mEchoVolume[channel]) >> 7);
		return SClamp16(mainvolOutput + echoOutput);
	}

	void EchoRead(int channel)
	{
		uint32 address = (mEchoAddress + (uint32)channel * 2) & 0xffff;
		uint32 lo = mApuRam[address];
		address = (address + 1) & 0xffff;
		uint32 hi = mApuRam[address];
		int32 s = (int32)(int16)((hi << 8) + lo);
		mEchoHistory[channel * 8 + (int)mEchoHistoryOffset] = s >> 1;
	}

	void EchoWrite(int channel)
	{
		if (!mEchoReadonlyL)
		{
			uint32 address = (mEchoAddress + (uint32)channel * 2) & 0xffff;
			int32 sample = mEchoOutput[channel];
			mApuRam[address] = (uint8)(sample & 0xff);
			address = (address + 1) & 0xffff;
			mApuRam[address] = (uint8)((sample >> 8) & 0xff);
		}
		mEchoOutput[channel] = 0;
	}

	void Echo22()
	{
		// history
		mEchoHistoryOffset = (mEchoHistoryOffset + 1) & 7;

		mEchoAddress = ((mEchoPageL << 8) + mEchoOffset) & 0xffff;
		EchoRead(0);

		// FIR
		int32 l = CalculateFIR(0, 0);
		int32 r = CalculateFIR(1, 0);

		mEchoInput[0] = I17(l);
		mEchoInput[1] = I17(r);
	}

	void Echo23()
	{
		int32 l = CalculateFIR(0, 1) + CalculateFIR(0, 2);
		int32 r = CalculateFIR(1, 1) + CalculateFIR(1, 2);

		mEchoInput[0] = I17(mEchoInput[0] + l);
		mEchoInput[1] = I17(mEchoInput[1] + r);

		EchoRead(1);
	}

	void Echo24()
	{
		int32 l = CalculateFIR(0, 3) + CalculateFIR(0, 4) + CalculateFIR(0, 5);
		int32 r = CalculateFIR(1, 3) + CalculateFIR(1, 4) + CalculateFIR(1, 5);

		mEchoInput[0] = I17(mEchoInput[0] + l);
		mEchoInput[1] = I17(mEchoInput[1] + r);
	}

	void Echo25()
	{
		int32 l = mEchoInput[0] + CalculateFIR(0, 6);
		int32 r = mEchoInput[1] + CalculateFIR(1, 6);

		l = I16(l);
		r = I16(r);

		l += I16(CalculateFIR(0, 7));
		r += I16(CalculateFIR(1, 7));

		mEchoInput[0] = SClamp16(l) & ~1;
		mEchoInput[1] = SClamp16(r) & ~1;
	}

	void Echo26()
	{
		// left output volumes (save sample for next clock so we can output both together)
		mMvOutput[0] = EchoOutput(0);

		// echo feedback
		int32 l = mEchoOutput[0] + I16((mEchoInput[0] * mEchoFeedback) >> 7);
		int32 r = mEchoOutput[1] + I16((mEchoInput[1] * mEchoFeedback) >> 7);

		mEchoOutput[0] = SClamp16(l) & ~1;
		mEchoOutput[1] = SClamp16(r) & ~1;
	}

	void Echo27()
	{
		int32 outl = mMvOutput[0];
		int32 outr = EchoOutput(1);
		mMvOutput[0] = 0;
		mMvOutput[1] = 0;

		// todo (ares): global muting isn't this simple
		if (mMvMute)
		{
			outl = 0;
			outr = 0;
		}

		// output sample to DAC
		Sample(outl, outr);
	}

	void Echo28()
	{
		mEchoReadonlyL = mEchoReadonly;
	}

	void Echo29()
	{
		mEchoPageL = mEchoPage;

		if (mEchoOffset == 0) mEchoLength = (mEchoDelay << 11) & 0xffff;

		mEchoOffset = (mEchoOffset + 4) & 0xffff;
		if (mEchoOffset >= mEchoLength) mEchoOffset = 0;

		// write left echo
		EchoWrite(0);

		mEchoReadonlyL = mEchoReadonly;
	}

	void Echo30()
	{
		// write right echo
		EchoWrite(1);
	}

	// ---- dsp.cpp ----
	void Tick()
	{
		mThread.Step(3 * 8);
		mThread.Synchronize(mSys.mSmp.mThread);
	}

	void Sample(int32 left, int32 right)
	{
		let n = mAudio.Count;
		mAudio[mAudioWrite % n] = (float)left / 32768.0f;
		mAudio[(mAudioWrite + 1) % n] = (float)right / 32768.0f;
		mAudioWrite += 2;
		if (mAudioWrite - mAudioRead > n) mAudioRead = mAudioWrite - n; // drop oldest
	}

	public int Drain(float* buffer, int capacity)
	{
		int avail = mAudioWrite - mAudioRead;
		int count = Math.Min(avail, capacity);
		let n = mAudio.Count;
		for (int i < count) buffer[i] = mAudio[(mAudioRead + i) % n];
		mAudioRead += count;
		return count;
	}

	public void Main()
	{
		Voice5(mVoice[0]);
		Voice2(mVoice[1]);
		Tick();

		Voice6(mVoice[0]);
		Voice3(mVoice[1]);
		Tick();

		Voice7(mVoice[0]);
		Voice4(mVoice[1]);
		Voice1(mVoice[3]);
		Tick();

		Voice8(mVoice[0]);
		Voice5(mVoice[1]);
		Voice2(mVoice[2]);
		Tick();

		Voice9(mVoice[0]);
		Voice6(mVoice[1]);
		Voice3(mVoice[2]);
		Tick();

		Voice7(mVoice[1]);
		Voice4(mVoice[2]);
		Voice1(mVoice[4]);
		Tick();

		Voice8(mVoice[1]);
		Voice5(mVoice[2]);
		Voice2(mVoice[3]);
		Tick();

		Voice9(mVoice[1]);
		Voice6(mVoice[2]);
		Voice3(mVoice[3]);
		Tick();

		Voice7(mVoice[2]);
		Voice4(mVoice[3]);
		Voice1(mVoice[5]);
		Tick();

		Voice8(mVoice[2]);
		Voice5(mVoice[3]);
		Voice2(mVoice[4]);
		Tick();

		Voice9(mVoice[2]);
		Voice6(mVoice[3]);
		Voice3(mVoice[4]);
		Tick();

		Voice7(mVoice[3]);
		Voice4(mVoice[4]);
		Voice1(mVoice[6]);
		Tick();

		Voice8(mVoice[3]);
		Voice5(mVoice[4]);
		Voice2(mVoice[5]);
		Tick();

		Voice9(mVoice[3]);
		Voice6(mVoice[4]);
		Voice3(mVoice[5]);
		Tick();

		Voice7(mVoice[4]);
		Voice4(mVoice[5]);
		Voice1(mVoice[7]);
		Tick();

		Voice8(mVoice[4]);
		Voice5(mVoice[5]);
		Voice2(mVoice[6]);
		Tick();

		Voice9(mVoice[4]);
		Voice6(mVoice[5]);
		Voice3(mVoice[6]);
		Tick();

		Voice1(mVoice[0]);
		Voice7(mVoice[5]);
		Voice4(mVoice[6]);
		Tick();

		Voice8(mVoice[5]);
		Voice5(mVoice[6]);
		Voice2(mVoice[7]);
		Tick();

		Voice9(mVoice[5]);
		Voice6(mVoice[6]);
		Voice3(mVoice[7]);
		Tick();

		Voice1(mVoice[1]);
		Voice7(mVoice[6]);
		Voice4(mVoice[7]);
		Tick();

		Voice8(mVoice[6]);
		Voice5(mVoice[7]);
		Voice2(mVoice[0]);
		Tick();

		Voice3a(mVoice[0]);
		Voice9(mVoice[6]);
		Voice6(mVoice[7]);
		Echo22();
		Tick();

		Voice7(mVoice[7]);
		Echo23();
		Tick();

		Voice8(mVoice[7]);
		Echo24();
		Tick();

		Voice3b(mVoice[0]);
		Voice9(mVoice[7]);
		Echo25();
		Tick();

		Echo26();
		Tick();

		Misc27();
		Echo27();
		Tick();

		Misc28();
		Echo28();
		Tick();

		Misc29();
		Echo29();
		Tick();

		Misc30();
		Voice3c(mVoice[0]);
		Echo30();
		Tick();

		Voice4(mVoice[0]);
		Voice1(mVoice[2]);
		Tick();
	}
}
