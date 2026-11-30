// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
using System;

namespace BeefEmu.PS1;

// Sound processing unit (ares ps1/spu). 24 ADPCM voices, ADSR, noise, reverb and CD audio mixing, one sample every
// three ticks of a 132.3 kHz thread, i.e. 44.1 kHz stereo output.
class Spu : MemDevice, IThreadMain
{
	static int32 Amplify(int32 sample, int32 volume) => (int32)(((int64)sample * volume) >> 15);

	static int32 SClamp16(int32 v) => v < -32768 ? -32768 : v > 32767 ? 32767 : v;

	static int32 SClip(int32 v, int32 bits)
	{
		let shift = 32 - bits;
		return (v << shift) >> shift;
	}

	public struct AdsrEntry { public int32 increment, step; }

	public class Envelope
	{
		public int32 counter;
		public int32 rate; // 7 bits
		public bool decreasing, exponential;

		public void Reset(int32 rateIn, bool decreasingIn, bool exponentialIn, int32 rateMask = 0x7f)
		{
			rate = rateIn & 0x7f;
			decreasing = decreasingIn;
			exponential = exponentialIn;
			counter = rate >= 48 && (rate & rateMask) == rateMask ? -1 : 0;
		}

		public int32 Tick(Spu spu, int32 levelIn)
		{
			int32 level = levelIn;
			if (counter < 0) return level;
			let entry = spu.mAdsr[(decreasing ? 1 : 0) * 128 + rate];
			int32 increment = entry.increment;
			int32 step = entry.step;
			if (exponential)
			{
				if (decreasing) step = Amplify(step, level);
				else if (level > 0x6000)
				{
					if (rate < 40) step >>= 2;
					else if (rate >= 44) increment >>= 2;
					else { step >>= 1; increment >>= 1; }
				}
			}
			counter += Math.Max(1, increment);
			if (counter < 0x8000) return level;
			counter = 0;
			level += step;
			if (level < 0x0000) level = 0x0000;
			if (level > 0x7fff) level = 0x7fff;
			return (int16)level;
		}
	}

	public class VolumeSweep : Envelope
	{
		public bool active, sweep, negative;
		public int32 level; // i15
		public int32 current; // i16

		public void ResetSweep()
		{
			if (!sweep)
			{
				active = false;
				current = (int16)(level << 1);
			}
			else
			{
				Reset(rate, decreasing, exponential);
				active = counter >= 0;
			}
		}

		public void TickSweep(Spu spu)
		{
			if (active)
			{
				current = (int16)Tick(spu, current);
				active = decreasing ? current > 0x0000 : current < 0x7fff;
			}
		}

		public void WriteReg(uint32 data)
		{
			level = SClip((int32)(data & 0x7fff), 15);
			rate = (int32)(data & 0x7f);
			negative = ((data >> 12) & 1) != 0;
			decreasing = ((data >> 13) & 1) != 0;
			exponential = ((data >> 14) & 1) != 0;
			sweep = ((data >> 15) & 1) != 0;
		}

		public uint32 ReadReg() => ((uint32)level & 0x7fff) | (sweep ? 0x8000U : 0);
	}

	enum Phase : uint32 { Off, Attack, Decay, Sustain, Release }

	class Voice
	{
		public Spu self;
		public int id;

		// adpcm
		public uint32 startAddress, repeatAddress; // 19 bit
		public uint32 sampleRate;
		public uint32 currentAddress;
		public bool hasSamples, ignoreLoopAddress;
		public int16[2] lastSamples;
		public int16[3] previousSamples;
		public int16[28] currentSamples;

		// block
		public uint32 shift, filter;
		public bool loopEnd, loopRepeat, loopStart;
		public uint8[28] brr;

		// attack/decay/sustain/release
		public uint32 attackRate;
		public bool attackExponential;
		public uint32 decayRate;
		public uint32 sustainLevel;
		public bool sustainExponential, sustainDecrease;
		public uint32 sustainRate;
		public bool sustainUnknown;
		public bool releaseExponential;
		public uint32 releaseRate;

		public Phase phase = .Off;
		public int32 volumeAdsr; // i16
		public int32 lastVolume;
		public int32 target;

		public uint32[2] currentVolume;

		public VolumeSweep[2] volume = .(new .(), new .());
		public Envelope envelope = new .();
		public uint32 counter;
		public uint32 keyOnDelay;
		public bool pmon, non, eon, kon, koff, endx;

		public this(Spu spu, int index) { self = spu; id = index; }

		public ~this()
		{
			delete volume[0];
			delete volume[1];
			delete envelope;
		}

		public void ResetState()
		{
			startAddress = 0; repeatAddress = 0; sampleRate = 0; currentAddress = 0;
			hasSamples = false; ignoreLoopAddress = false;
			lastSamples = default; previousSamples = default; currentSamples = default;
			shift = 0; filter = 0; loopEnd = false; loopRepeat = false; loopStart = false; brr = default;
			attackRate = 0; attackExponential = false; decayRate = 0; sustainLevel = 0;
			sustainExponential = false; sustainDecrease = false; sustainRate = 0; sustainUnknown = false;
			releaseExponential = false; releaseRate = 0;
			phase = .Off; volumeAdsr = 0; lastVolume = 0; target = 0;
			currentVolume = default;
			for (let v in volume) { v.active = false; v.sweep = false; v.negative = false; v.level = 0; v.current = 0; v.counter = 0; v.rate = 0; v.decreasing = false; v.exponential = false; }
			envelope.counter = 0; envelope.rate = 0; envelope.decreasing = false; envelope.exponential = false;
			counter = 0; keyOnDelay = 0;
			pmon = false; non = false; eon = false; kon = false; koff = false; endx = false;
		}

		void ReadBlock()
		{
			uint32 address = currentAddress;
			uint32 header = self.ReadRAM(address);
			shift = (header & 15) > 12 ? 9 : (header & 15);
			filter = ((header >> 4) & 7) > 4 ? 4 : ((header >> 4) & 7);
			loopEnd = ((header >> 8) & 1) != 0;
			loopRepeat = ((header >> 9) & 1) != 0;
			loopStart = ((header >> 10) & 1) != 0;
			address = (address + 2) & 0x7ffff;

			for (int word < 7)
			{
				uint32 data = self.ReadRAM(address);
				brr[word << 2 | 0] = (uint8)((data >> 0) & 15);
				brr[word << 2 | 1] = (uint8)((data >> 4) & 15);
				brr[word << 2 | 2] = (uint8)((data >> 8) & 15);
				brr[word << 2 | 3] = (uint8)((data >> 12) & 15);
				address = (address + 2) & 0x7ffff;
			}
		}

		void DecodeBlock()
		{
			int32[5] positive = .(0, 60, 115, 98, 122);
			int32[5] negative = .(0, 0, -52, -55, -60);

			// cache samples for later interpolation
			previousSamples[0] = currentSamples[25];
			previousSamples[1] = currentSamples[26];
			previousSamples[2] = currentSamples[27];

			int32 last0 = lastSamples[0], last1 = lastSamples[1];
			for (int nibble < 28)
			{
				int32 sample = (int32)((int16)((uint32)brr[nibble] << 12) >> (int32)shift);
				sample += (last0 * positive[filter]) >> 6;
				sample += (last1 * negative[filter]) >> 6;
				last1 = last0;
				last0 = SClamp16(sample);
				currentSamples[nibble] = (int16)last0;
			}
			lastSamples[0] = (int16)last0;
			lastSamples[1] = (int16)last1;
		}

		int32 GaussianRead(int32 index)
		{
			if (index < 0) return previousSamples[index + 3];
			return currentSamples[index];
		}

		int32 GaussianInterpolate()
		{
			int32 g = (int32)((counter >> 4) & 255);
			int32 s = (int32)((counter >> 12) & 31);
			int32 sum = 0;
			sum += (int32)self.mGauss[255 - g] * GaussianRead(s - 3);
			sum += (int32)self.mGauss[511 - g] * GaussianRead(s - 2);
			sum += (int32)self.mGauss[256 + g] * GaussianRead(s - 1);
			sum += (int32)self.mGauss[0 + g] * GaussianRead(s - 0);
			return sum >> 15;
		}

		public void Sample(int32 modulation, out int32 l, out int32 r)
		{
			l = 0;
			r = 0;
			if (keyOnDelay != 0)
			{
				if (keyOnDelay == 4) endx = false;
				keyOnDelay--;
				if (keyOnDelay != 0)
				{
					uint32 header = self.ReadRAM(currentAddress);
					if (((header >> 10) & 1) != 0) repeatAddress = currentAddress;
				}
				lastVolume = 0;
				return;
			}
			if (phase == .Off && !self.mIrqEnable)
			{
				lastVolume = 0;
				return;
			}

			if (!hasSamples)
			{
				ReadBlock();
				DecodeBlock();
				hasSamples = true;

				if (loopStart && !ignoreLoopAddress) repeatAddress = currentAddress;
			}

			int32 vol = 0;
			if (non) vol = self.mNoiseLevel;
			else vol = GaussianInterpolate();
			vol = Amplify(vol, volumeAdsr);
			lastVolume = vol;
			if (phase != .Off) TickEnvelope();

			uint16 step = (uint16)sampleRate;
			if (pmon) step = (uint16)Amplify((int16)step, SClamp16(modulation) + 0x8000);
			counter += Math.Min((uint32)step, 0x3fffU);
			if ((counter >> 12) >= 28)
			{
				counter -= 28U << 12;
				hasSamples = false;
				currentAddress = (currentAddress + 16) & 0x7ffff;
				if (loopEnd)
				{
					endx = true;
					currentAddress = repeatAddress & ~15U;
					if (!loopRepeat) ForceOff();
				}
			}

			l = Amplify(vol, volume[0].current);
			r = Amplify(vol, volume[1].current);
			volume[0].TickSweep(self);
			volume[1].TickSweep(self);
		}

		void TickEnvelope()
		{
			if (phase == .Off) return;
			volumeAdsr = (int16)envelope.Tick(self, volumeAdsr);
			if (phase == .Sustain) return;
			if (!envelope.decreasing && volumeAdsr >= target) AdvancePhase();
			if (envelope.decreasing && volumeAdsr <= target) AdvancePhase();
		}

		void AdvancePhase()
		{
			switch (phase)
			{
			case .Attack: phase = .Decay; UpdateEnvelope();
			case .Decay: phase = .Sustain; UpdateEnvelope();
			case .Sustain: phase = .Sustain; // holds until key off
			case .Release: phase = .Off; UpdateEnvelope();
			default:
			}
		}

		public void UpdateEnvelope()
		{
			switch (phase)
			{
			case .Off:
				target = 0;
				envelope.Reset(0, false, false);
			case .Attack:
				target = 0x7fff;
				envelope.Reset((int32)attackRate, false, attackExponential);
			case .Decay:
				target = Math.Min((int32)(sustainLevel + 1) << 11, 0x7fff);
				envelope.Reset((int32)(decayRate << 2), true, true);
			case .Sustain:
				target = 0;
				envelope.Reset((int32)sustainRate, sustainDecrease, sustainExponential);
			case .Release:
				target = 0;
				envelope.Reset((int32)(releaseRate << 2), true, releaseExponential, 0x7c); // five-bit release rate
			}
		}

		public void ForceOff()
		{
			keyOnDelay = 0;
			if (phase == .Off) return;
			phase = .Off;
			volumeAdsr = 0;
		}

		public void KeyOff()
		{
			koff = false;
			if (phase == .Off) return;
			if (phase == .Release) return;
			phase = .Release;
			UpdateEnvelope();
		}

		public void KeyOn()
		{
			kon = false;
			currentAddress = startAddress & ~15U;
			hasSamples = false;
			ignoreLoopAddress = false;
			lastSamples[0] = 0;
			lastSamples[1] = 0;
			keyOnDelay = 4;
			phase = .Attack;
			volumeAdsr = 0;
			UpdateEnvelope();
		}
	}

	Ps1 mSys;
	public Thread mThread;
	public uint64 ClockOrMax => mThread.mClock;
	public RamBlock mRam = new .() ~ delete _;

	public AdsrEntry[256] mAdsr;
	public int16[512] mGauss;
	Voice[24] mVoice;
	public VolumeSweep[2] mVolume = .(new .(), new .());

	// master
	bool mMasterEnable, mMasterUnmute;

	// noise
	uint32 mNoiseStep, mNoiseShift;
	public int32 mNoiseLevel;
	uint32 mNoiseCount;

	// transfer
	uint32 mTransferMode, mTransferType, mTransferAddress, mTransferCurrent, mTransferSamplePhase;
	bool mTransferRequest, mTransferUnknown0;
	uint32 mTransferUnknown4;

	// irq
	public bool mIrqEnable;
	bool mIrqFlag;
	uint32 mIrqAddress;

	// cd audio / external
	bool mCdEnable, mCdReverb, mExtEnable, mExtReverb;
	uint32[2] mCdVolume, mExtVolume, mCurrentVolume;

	// reverb
	bool mRvEnable;
	uint32 mVLout, mVRout, mMBase;
	uint16[32] mRv; // 0x1dc0.. in address order
	int16[2] mLastInput;
	int32[2] mLastOutput;
	int16[256] mDown; // [2][128]
	int16[128] mUp; // [2][64]
	int32 mResamplePos; // 6 bit
	uint32 mBaseAddress, mCurrentAddress; // 18 bit

	uint32 mCaptureAddress; // 10 bit
	uint16[2] mUnknown1dbc;
	uint16[16] mUnknown1e60;

	RingQueue<uint16> mFifo = new .(32) ~ delete _;

	// audio out
	float[] mAudio = new float[1 << 17] ~ delete _;
	int mAudioHead, mAudioTail; // in floats, stereo interleaved

	static readonly int16[20] sCoef = .(-1, 2, -10, 35, -103, 266, -616, 1332, -2960, 10246, 10246, -2960, 1332, -616, 266, -103, 35, -10, 2, -1);

	public this(Ps1 sys)
	{
		mSys = sys;
		mThread = new Thread(sys.mSched, this);
		for (int i < 24) mVoice[i] = new Voice(this, i);
		mRam.Allocate(512 * 1024);
		ConstructAdsr();
		ConstructGauss();
	}

	public ~this()
	{
		delete mThread;
		for (let v in mVoice) delete v;
		delete mVolume[0];
		delete mVolume[1];
	}

	void ConstructAdsr()
	{
		for (int decreasing < 2)
		{
			for (int rate < 128)
			{
				var entry = ref mAdsr[decreasing * 128 + rate];
				if (rate < 48)
				{
					entry.increment = 0x8000;
					if (decreasing == 0) entry.step = (int32)((7 - (rate & 3)) << (11 - (rate >> 2)));
					else entry.step = (int32)((-8 + (rate & 3)) << (11 - (rate >> 2)));
				}
				else
				{
					entry.increment = (int32)Math.Max(1, 0x8000 >> ((rate >> 2) - 11));
					if (decreasing == 0) entry.step = (int32)(7 - (rate & 3));
					else entry.step = (int32)(-8 + (rate & 3));
				}
			}
		}
	}

	void ConstructGauss()
	{
		double[512] table = default;
		for (int n < 512)
		{
			double k = 0.5 + n;
			double s = Math.Sin(Math.PI_d * k * 2.048 / 1024);
			double t = (Math.Cos(Math.PI_d * k * 2.000 / 1023) - 1) * 0.50;
			double u = (Math.Cos(Math.PI_d * k * 4.000 / 1023) - 1) * 0.08;
			double r = s * (t + u + 1.0) / k;
			table[511 - n] = r;
		}
		double total = 0.0;
		for (int n < 512) total += table[n];
		double scale = 0x7f80 * 128 / total;
		for (int n < 512) table[n] *= scale;
		for (int phase < 128)
		{
			double sum = 0.0;
			sum += table[phase + 0];
			sum += table[phase + 256];
			sum += table[511 - phase];
			sum += table[255 - phase];
			double diff = (sum - 0x7f80) / 4;
			mGauss[phase + 0] = (int16)Math.Round(table[phase + 0] - diff);
			mGauss[phase + 256] = (int16)Math.Round(table[phase + 256] - diff);
			mGauss[511 - phase] = (int16)Math.Round(table[511 - phase] - diff);
			mGauss[255 - phase] = (int16)Math.Round(table[255 - phase] - diff);
		}
	}

	// ---- audio ring ----
	void PushFrame(float l, float r)
	{
		let cap = mAudio.Count;
		mAudio[mAudioHead] = l;
		mAudio[(mAudioHead + 1) % cap] = r;
		mAudioHead = (mAudioHead + 2) % cap;
		if (mAudioHead == mAudioTail) mAudioTail = (mAudioTail + 2) % cap; // overflow: drop oldest
	}

	public int Drain(float* buffer, int capacity)
	{
		int n = 0;
		let cap = mAudio.Count;
		while (n + 1 < capacity && mAudioTail != mAudioHead)
		{
			buffer[n++] = mAudio[mAudioTail];
			buffer[n++] = mAudio[(mAudioTail + 1) % cap];
			mAudioTail = (mAudioTail + 2) % cap;
		}
		return n;
	}

	// ---- thread ----
	public void Main()
	{
		if (mTransferMode == 2 && !mFifo.Empty)
		{
			if (mFifo.Size >= 8) FifoWriteBlock();
			else if (mTransferType == 2) FifoWriteManual();
		}
		if (mTransferMode == 3 && mFifo.Size <= 24) FifoReadBlock();
		if (mTransferMode == 2 && mFifo.Size < 8) mTransferRequest = true;
		if (mTransferMode == 3 && mFifo.Full) mTransferRequest = true;
		if (mTransferSamplePhase == 0) Sample();
		mTransferSamplePhase = (mTransferSamplePhase + 1) % 3;
		Step(1);
	}

	void Step(uint32 clocks)
	{
		mThread.Step(clocks);
		mThread.Synchronize();
	}

	void Sample()
	{
		int32 lsum = 0, lreverb = 0;
		int32 rsum = 0, rreverb = 0;
		int32 lcd = (int16)((int32)mSys.mDisc.mCddaLeft + (int32)mSys.mDisc.mXaLeft);
		int32 rcd = (int16)((int32)mSys.mDisc.mCddaRight + (int32)mSys.mDisc.mXaRight);
		int32 modulation = 0;
		for (let voice in mVoice)
		{
			int32 lv, rv;
			voice.Sample(modulation, out lv, out rv);
			modulation = voice.lastVolume;
			lsum += lv;
			rsum += rv;
			if (voice.eon)
			{
				lreverb += lv;
				rreverb += rv;
			}
			if (voice.koff) voice.KeyOff();
			if (voice.kon) voice.KeyOn();
		}
		if (!mMasterUnmute || !mMasterEnable)
		{
			lsum = 0; rsum = 0; lreverb = 0; rreverb = 0;
		}
		NoiseUpdate();
		CaptureVolume(0, (int16)lcd);
		CaptureVolume(1, (int16)rcd);
		if (mCdEnable)
		{
			lcd = Amplify(lcd, (int16)mCdVolume[0]);
			rcd = Amplify(rcd, (int16)mCdVolume[1]);
			lsum += lcd;
			rsum += rcd;
			if (mCdReverb)
			{
				lreverb += lcd;
				rreverb += rcd;
			}
		}
		int32 lfb, rfb;
		ReverbProcess((int16)SClamp16(lreverb), (int16)SClamp16(rreverb), out lfb, out rfb);
		lsum = Amplify(SClamp16(lsum + lfb), mVolume[0].current);
		rsum = Amplify(SClamp16(rsum + rfb), mVolume[1].current);
		mVolume[0].TickSweep(this);
		mVolume[1].TickSweep(this);
		CaptureVolume(2, (int16)SClamp16(mVoice[1].lastVolume));
		CaptureVolume(3, (int16)SClamp16(mVoice[3].lastVolume));
		mCaptureAddress = (mCaptureAddress + 2) & 0x3ff;
		PushFrame((float)lsum / 32768.0f, (float)rsum / 32768.0f);
	}

	void NoiseUpdate()
	{
		uint8[64] wave = .(
			1, 0, 0, 1, 0, 1, 1, 0,
			1, 0, 0, 1, 0, 1, 1, 0,
			1, 0, 0, 1, 0, 1, 1, 0,
			1, 0, 0, 1, 0, 1, 1, 0,
			0, 1, 1, 0, 1, 0, 0, 1,
			0, 1, 1, 0, 1, 0, 0, 1,
			0, 1, 1, 0, 1, 0, 0, 1,
			0, 1, 1, 0, 1, 0, 0, 1);
		uint32[4] frequency = .(0, 84, 140, 180);

		mNoiseCount += 0x10000 + frequency[mNoiseStep];
		if ((uint16)mNoiseCount >= 210) mNoiseCount = mNoiseCount + 0x10000 - frequency[mNoiseStep];
		uint32 limit = (0x8000U >> (int32)mNoiseShift) << 16;
		if (mNoiseCount < limit) return;
		mNoiseCount %= limit;
		mNoiseLevel = (int16)(((uint32)mNoiseLevel << 1) | wave[((uint32)mNoiseLevel >> 10) & 63]);
	}

	void CaptureVolume(uint32 channel, int16 volume)
	{
		uint32 address = (channel * 0x400 + mCaptureAddress) & 0xffff;
		if (((mTransferType >> 1) & 1) != 0 || ((mTransferType >> 2) & 1) != 0) { WriteRAM(address, (uint16)volume); return; }
		mRam.WriteHalf(address, (uint16)volume);
	}

	// ---- reverb ----
	uint32 RvAddress(uint32 address)
	{
		uint32 offset = mCurrentAddress + (address & 0x3ffff);
		offset += mBaseAddress & (uint32)(((int32)(offset << 13)) >> 31);
		return (offset & 0x3ffff) * 2;
	}

	int32 RvRead(uint32 virtualAddress, int32 offset = 0)
	{
		uint32 real = RvAddress((virtualAddress << 2) + (uint32)offset);
		return (int16)ReadRAM(real);
	}

	void RvWrite(uint32 virtualAddress, int32 data)
	{
		uint32 real = RvAddress(virtualAddress << 2);
		WriteRAM(real, (uint16)data);
	}

	int32 Iiasm(int32 sample, int32 alpha)
	{
		if (alpha == -32768) return sample == -32768 ? 0 : sample * -65536;
		return sample * (32768 - alpha);
	}

	int32 R2244(bool phase, int16* source)
	{
		int32 output = 0;
		if (phase) output = source[9];
		else
		{
			for (int n < 20) output += (int32)sCoef[n] * source[n];
			output = SClamp16(output >> 14);
		}
		return output;
	}

	int32 R4422(int16* source)
	{
		int32 output = 0;
		for (int n < 20) output += (int32)sCoef[n] * source[n * 2];
		output += 0x4000 * (int32)source[19];
		return SClamp16(output >> 15);
	}

	void ReverbProcess(int16 linput, int16 rinput, out int32 loutput, out int32 routput)
	{
		let pos = mResamplePos;
		mLastInput[0] = linput; mDown[pos | 0x00] = linput; mDown[pos | 0x40] = linput;
		mLastInput[1] = rinput; mDown[128 + (pos | 0x00)] = rinput; mDown[128 + (pos | 0x40)] = rinput;

		int32 lo, ro;
		int upIndex = ((pos - 39) & 0x3f) >> 1;
		if ((pos & 1) != 0)
		{
			ReverbCompute();
			lo = R2244(true, &mUp[upIndex]);
			ro = R2244(true, &mUp[64 + upIndex]);
		}
		else
		{
			lo = R2244(false, &mUp[upIndex]);
			ro = R2244(false, &mUp[64 + upIndex]);
		}
		mResamplePos = (mResamplePos + 1) & 63;

		mLastOutput[0] = lo = Amplify(lo, (int16)mVLout);
		mLastOutput[1] = ro = Amplify(ro, (int16)mVRout);
		loutput = lo;
		routput = ro;
	}

	void ReverbCompute()
	{
		let pos = mResamplePos;
		int32 ldown = R4422(&mDown[(pos - 39) & 0x3f]);
		int32 rdown = R4422(&mDown[128 + ((pos - 39) & 0x3f)]);

		// register shorthands (mRv in address order)
		uint32 FB_SRC_A = mRv[0], FB_SRC_B = mRv[1];
		int32 IIR_ALPHA = (int16)mRv[2];
		int32 ACC_COEF_A = (int16)mRv[3], ACC_COEF_B = (int16)mRv[4], ACC_COEF_C = (int16)mRv[5], ACC_COEF_D = (int16)mRv[6];
		int32 IIR_COEF = (int16)mRv[7], FB_ALPHA = (int16)mRv[8], FB_X = (int16)mRv[9];
		uint32 IIR_DEST_A0 = mRv[10], IIR_DEST_A1 = mRv[11];
		uint32 ACC_SRC_A0 = mRv[12], ACC_SRC_A1 = mRv[13], ACC_SRC_B0 = mRv[14], ACC_SRC_B1 = mRv[15];
		uint32 IIR_SRC_A0 = mRv[16], IIR_SRC_A1 = mRv[17];
		uint32 IIR_DEST_B0 = mRv[18], IIR_DEST_B1 = mRv[19];
		uint32 ACC_SRC_C0 = mRv[20], ACC_SRC_C1 = mRv[21], ACC_SRC_D0 = mRv[22], ACC_SRC_D1 = mRv[23];
		uint32 IIR_SRC_B1 = mRv[24], IIR_SRC_B0 = mRv[25];
		uint32 MIX_DEST_A0 = mRv[26], MIX_DEST_A1 = mRv[27], MIX_DEST_B0 = mRv[28], MIX_DEST_B1 = mRv[29];
		int32 IN_COEF_L = (int16)mRv[30], IN_COEF_R = (int16)mRv[31];

		if (mRvEnable)
		{
			int32 IIR_INPUT_A0 = (int16)SClamp16(((RvRead(IIR_SRC_A0) * IIR_COEF) >> 15) + ((ldown * IN_COEF_L) >> 15));
			int32 IIR_INPUT_A1 = (int16)SClamp16(((RvRead(IIR_SRC_A1) * IIR_COEF) >> 15) + ((rdown * IN_COEF_R) >> 15));
			int32 IIR_INPUT_B0 = (int16)SClamp16(((RvRead(IIR_SRC_B0) * IIR_COEF) >> 15) + ((ldown * IN_COEF_L) >> 15));
			int32 IIR_INPUT_B1 = (int16)SClamp16(((RvRead(IIR_SRC_B1) * IIR_COEF) >> 15) + ((rdown * IN_COEF_R) >> 15));

			int32 IIR_A0 = (int16)SClamp16((((IIR_INPUT_A0 * IIR_ALPHA) >> 14) + (Iiasm(RvRead(IIR_DEST_A0, -1), IIR_ALPHA) >> 14)) >> 1);
			int32 IIR_A1 = (int16)SClamp16((((IIR_INPUT_A1 * IIR_ALPHA) >> 14) + (Iiasm(RvRead(IIR_DEST_A1, -1), IIR_ALPHA) >> 14)) >> 1);
			int32 IIR_B0 = (int16)SClamp16((((IIR_INPUT_B0 * IIR_ALPHA) >> 14) + (Iiasm(RvRead(IIR_DEST_B0, -1), IIR_ALPHA) >> 14)) >> 1);
			int32 IIR_B1 = (int16)SClamp16((((IIR_INPUT_B1 * IIR_ALPHA) >> 14) + (Iiasm(RvRead(IIR_DEST_B1, -1), IIR_ALPHA) >> 14)) >> 1);

			RvWrite(IIR_DEST_A0, IIR_A0);
			RvWrite(IIR_DEST_A1, IIR_A1);
			RvWrite(IIR_DEST_B0, IIR_B0);
			RvWrite(IIR_DEST_B1, IIR_B1);

			int32 ACC0 = (int16)SClamp16((((RvRead(ACC_SRC_A0) * ACC_COEF_A) >> 14) + ((RvRead(ACC_SRC_B0) * ACC_COEF_B) >> 14) + ((RvRead(ACC_SRC_C0) * ACC_COEF_C) >> 14) + ((RvRead(ACC_SRC_D0) * ACC_COEF_D) >> 14)) >> 1);
			int32 ACC1 = (int16)SClamp16((((RvRead(ACC_SRC_A1) * ACC_COEF_A) >> 14) + ((RvRead(ACC_SRC_B1) * ACC_COEF_B) >> 14) + ((RvRead(ACC_SRC_C1) * ACC_COEF_C) >> 14) + ((RvRead(ACC_SRC_D1) * ACC_COEF_D) >> 14)) >> 1);

			int32 FB_A0 = RvRead((uint32)(MIX_DEST_A0 - FB_SRC_A));
			int32 FB_A1 = RvRead((uint32)(MIX_DEST_A1 - FB_SRC_A));
			int32 FB_B0 = RvRead((uint32)(MIX_DEST_B0 - FB_SRC_B));
			int32 FB_B1 = RvRead((uint32)(MIX_DEST_B1 - FB_SRC_B));

			RvWrite(MIX_DEST_A0, SClamp16(ACC0 - ((FB_A0 * FB_ALPHA) >> 15)));
			RvWrite(MIX_DEST_A1, SClamp16(ACC1 - ((FB_A1 * FB_ALPHA) >> 15)));

			int32 invAlpha = (int16)(0x8000 ^ FB_ALPHA);
			RvWrite(MIX_DEST_B0, SClamp16(((FB_ALPHA * ACC0) >> 15) - ((FB_A0 * invAlpha) >> 15) - ((FB_B0 * FB_X) >> 15)));
			RvWrite(MIX_DEST_B1, SClamp16(((FB_ALPHA * ACC1) >> 15) - ((FB_A1 * invAlpha) >> 15) - ((FB_B1 * FB_X) >> 15)));
		}

		int upPos = pos >> 1;
		mUp[upPos | 0x00] = (int16)((RvRead(MIX_DEST_A0) + RvRead(MIX_DEST_B0)) >> 1);
		mUp[upPos | 0x20] = mUp[upPos | 0x00];
		mUp[64 + (upPos | 0x00)] = (int16)((RvRead(MIX_DEST_A1) + RvRead(MIX_DEST_B1)) >> 1);
		mUp[64 + (upPos | 0x20)] = mUp[64 + (upPos | 0x00)];

		mCurrentAddress = (mCurrentAddress + 1) & 0x3ffff;
		if (mCurrentAddress == 0) mCurrentAddress = mBaseAddress;
	}

	// ---- RAM / DMA ----
	void TestIRQ(uint32 address)
	{
		if (mIrqEnable && mIrqAddress == (uint16)(address >> 3))
		{
			if (mIrqFlag) return;
			mIrqFlag = true;
			mSys.mInterrupt.Raise((uint32)Interrupt.Src.SPU);
		}
	}

	public uint32 ReadRAM(uint32 address)
	{
		TestIRQ(address);
		return mRam.ReadHalf(address);
	}

	public void WriteRAM(uint32 address, uint32 data)
	{
		TestIRQ(address);
		mRam.WriteHalf(address, data);
	}

	public bool CanReadDMA() => mTransferMode == 3 && mTransferRequest && !mFifo.Empty;
	public bool CanWriteDMA() => mTransferMode == 2 && mTransferRequest && !mFifo.Full;

	public uint32 ReadDMA()
	{
		while (mFifo.Empty && mTransferMode == 3) mSys.mDma.StepClocks(16);
		if (mFifo.Empty) FifoReadBlock();
		uint32 data = (uint32)mFifo.Read(0) << 0;
		data |= (uint32)mFifo.Read(0) << 16;
		if (mFifo.Empty) mTransferRequest = false;
		return data;
	}

	public void WriteDMA(uint32 data)
	{
		while (mFifo.Full && mTransferMode == 2) mSys.mDma.StepClocks(16);
		if (mFifo.Full) FifoWriteBlock();
		mFifo.Write((uint16)(data >> 0));
		mFifo.Write((uint16)(data >> 16));
		if (mFifo.Full) mTransferRequest = false;
	}

	void FifoReadBlock()
	{
		if (mTransferType == 2)
		{
			for (int from < 8)
			{
				uint16 data = (uint16)ReadRAM(mTransferCurrent);
				mFifo.Write(data);
				mTransferCurrent = (mTransferCurrent + 2) & 0x7ffff;
			}
		}
		if (mTransferType == 3)
		{
			for (int from < 4)
			{
				uint16 data = (uint16)ReadRAM(mTransferCurrent);
				for (int to < 2) mFifo.Write(data);
				mTransferCurrent = (mTransferCurrent + 4) & 0x7ffff;
			}
		}
		if (mTransferType == 4)
		{
			for (int from < 2)
			{
				uint16 data = (uint16)ReadRAM(mTransferCurrent);
				for (int to < 4) mFifo.Write(data);
				mTransferCurrent = (mTransferCurrent + 8) & 0x7ffff;
			}
		}
		if (mTransferType == 5)
		{
			uint16 data = (uint16)ReadRAM(mTransferCurrent);
			for (int to < 8) mFifo.Write(data);
			mTransferCurrent = (mTransferCurrent + 16) & 0x7ffff;
		}
		if (mTransferType <= 1 || mTransferType >= 6)
		{
			uint16 data = (uint16)ReadRAM((mTransferCurrent + 14) & 0x7ffff);
			for (int to < 8) mFifo.Write(data);
			mTransferCurrent = (mTransferCurrent + 16) & 0x7ffff;
		}
	}

	void FifoWriteBlock()
	{
		uint16[8] data = default;
		for (int i < 8) data[i] = mFifo.Read(0);

		if (mTransferType == 2)
		{
			for (int from < 8)
			{
				WriteRAM(mTransferCurrent, data[from]);
				mTransferCurrent = (mTransferCurrent + 2) & 0x7ffff;
			}
		}
		if (mTransferType == 3)
		{
			for (int from < 4)
				for (int to < 2)
				{
					WriteRAM(mTransferCurrent, data[from * 2]);
					mTransferCurrent = (mTransferCurrent + 2) & 0x7ffff;
				}
		}
		if (mTransferType == 4)
		{
			for (int from < 2)
				for (int to < 4)
				{
					WriteRAM(mTransferCurrent, data[from * 4]);
					mTransferCurrent = (mTransferCurrent + 2) & 0x7ffff;
				}
		}
		if (mTransferType == 5)
		{
			for (int to < 8)
			{
				WriteRAM(mTransferCurrent, data[0]);
				mTransferCurrent = (mTransferCurrent + 2) & 0x7ffff;
			}
		}
		if (mTransferType <= 1 || mTransferType >= 6)
		{
			for (int to < 8)
			{
				WriteRAM(mTransferCurrent, data[7]);
				mTransferCurrent = (mTransferCurrent + 2) & 0x7ffff;
			}
		}
	}

	void FifoWriteManual()
	{
		if (mTransferType == 2)
		{
			while (!mFifo.Empty)
			{
				WriteRAM(mTransferCurrent, mFifo.Read(0));
				mTransferCurrent = (mTransferCurrent + 2) & 0x7ffff;
			}
			return;
		}
		while (mFifo.Size >= 8) FifoWriteBlock();
	}

	// ---- power ----
	public void Power(bool reset)
	{
		mThread.Create(44100 * 3);
		for (uint32 i = 0; i < mRam.mSize; i += 4) mRam.WriteWord(i, mSys.Rnd());

		mMasterEnable = false; mMasterUnmute = false;
		mNoiseStep = 0; mNoiseShift = 0; mNoiseLevel = 0; mNoiseCount = 0;
		mTransferMode = 0; mTransferType = 0; mTransferAddress = 0; mTransferCurrent = 0; mTransferSamplePhase = 0;
		mTransferRequest = false; mTransferUnknown0 = false; mTransferUnknown4 = 0;
		mIrqEnable = false; mIrqFlag = false; mIrqAddress = 0;
		for (let v in mVolume) { v.active = false; v.sweep = false; v.negative = false; v.level = 0; v.current = 0; v.counter = 0; v.rate = 0; v.decreasing = false; v.exponential = false; }
		mCdEnable = false; mCdReverb = false; mExtEnable = false; mExtReverb = false;
		mCdVolume = default; mExtVolume = default; mCurrentVolume = default;
		mRvEnable = false; mVLout = 0; mVRout = 0; mMBase = 0;
		mRv = default;
		mLastInput = default; mLastOutput = default; mDown = default; mUp = default;
		mResamplePos = 0; mBaseAddress = 0; mCurrentAddress = 0;
		for (let v in mVoice) v.ResetState();
		mCaptureAddress = 0;
		mUnknown1dbc = default; mUnknown1e60 = default;
		mFifo.Flush();
		mAudioHead = 0; mAudioTail = 0;
	}

	// ---- registers ----
	public override uint32 ReadByte(uint32 address) => 0;
	public override uint32 ReadWord(uint32 address) => 0;
	public override void WriteByte(uint32 address, uint32 value) {}
	public override void WriteWord(uint32 address, uint32 data) {}

	public override void WriteCycle(uint32 address, uint32 data, int size, uint32 byteEnable)
	{
		if (size != Sz.Half) { base.WriteCycle(address, data, size, byteEnable); return; }
		if (byteEnable == 0b10) return;
		WriteHalf(address, data);
	}


	public override uint32 ReadHalf(uint32 address)
	{
		uint32 data = 0;
		uint32 v = (address >> 4) & 31;

		if ((address & 0x1ffffe0f) == 0x1f801c00 && v < 24) return mVoice[v].volume[0].ReadReg();
		if ((address & 0x1ffffe0f) == 0x1f801c02 && v < 24) return mVoice[v].volume[1].ReadReg();
		if ((address & 0x1ffffe0f) == 0x1f801c04 && v < 24) return mVoice[v].sampleRate & 0xffff;
		if ((address & 0x1ffffe0f) == 0x1f801c06 && v < 24) return (mVoice[v].startAddress >> 3) & 0xffff;
		if ((address & 0x1ffffe0f) == 0x1f801c08 && v < 24)
		{
			let vo = mVoice[v];
			data = (vo.sustainLevel & 15) | ((vo.decayRate & 15) << 4) | ((vo.attackRate & 0x7f) << 8) | (vo.attackExponential ? 0x8000U : 0);
			return data;
		}
		if ((address & 0x1ffffe0f) == 0x1f801c0a && v < 24)
		{
			let vo = mVoice[v];
			data = (vo.releaseRate & 31) | (vo.releaseExponential ? 0x20U : 0) | ((vo.sustainRate & 0x7f) << 6)
				| (vo.sustainUnknown ? 0x2000U : 0) | (vo.sustainDecrease ? 0x4000U : 0) | (vo.sustainExponential ? 0x8000U : 0);
			return data;
		}
		if ((address & 0x1ffffe0f) == 0x1f801c0c && v < 24) return (uint32)mVoice[v].volumeAdsr & 0xffff;
		if ((address & 0x1ffffe0f) == 0x1f801c0e && v < 24) return (mVoice[v].repeatAddress >> 3) & 0xffff;

		if (address == 0x1f801d80) return mVolume[0].ReadReg();
		if (address == 0x1f801d82) return mVolume[1].ReadReg();
		if (address == 0x1f801d84) return mVLout;
		if (address == 0x1f801d86) return mVRout;

		if (address >= 0x1f801d88 && address <= 0x1f801d9e && (address & 1) == 0)
		{
			int reg = (int)((address - 0x1f801d88) >> 1); // 0..11, pairs of (low16, high8)
			int group = reg >> 1;
			int first = (reg & 1) != 0 ? 16 : 0;
			int count = (reg & 1) != 0 ? 8 : 16;
			for (int i < count)
			{
				let vo = mVoice[first + i];
				bool bit = false;
				switch (group)
				{
				case 0: bit = vo.kon;
				case 1: bit = vo.koff;
				case 2: bit = vo.pmon;
				case 3: bit = vo.non;
				case 4: bit = vo.eon;
				case 5: bit = vo.endx;
				}
				if (bit) data |= 1U << i;
			}
			return data;
		}

		if (address == 0x1f801da2) return mMBase;
		if (address == 0x1f801da4) return mIrqAddress;
		if (address == 0x1f801da6) return mTransferAddress;
		if (address == 0x1f801da8) return 0;

		if (address == 0x1f801daa)
		{
			data = (mCdEnable ? 1U : 0) | (mExtEnable ? 2U : 0) | (mCdReverb ? 4U : 0) | (mExtReverb ? 8U : 0)
				| (mTransferMode << 4) | (mIrqEnable ? 0x40U : 0) | (mRvEnable ? 0x80U : 0)
				| (mNoiseStep << 8) | (mNoiseShift << 10) | (mMasterUnmute ? 0x4000U : 0) | (mMasterEnable ? 0x8000U : 0);
			return data;
		}
		if (address == 0x1f801dac)
			return (mTransferUnknown0 ? 1U : 0) | (mTransferType << 1) | (mTransferUnknown4 << 4);
		if (address == 0x1f801dae)
		{
			data = (mCdEnable ? 1U : 0) | (mExtEnable ? 2U : 0) | (mCdReverb ? 4U : 0) | (mExtReverb ? 8U : 0)
				| (mTransferMode << 4) | (mIrqFlag ? 0x40U : 0);
			bool cr = CanReadDMA(), cw = CanWriteDMA();
			if (cr || cw) data |= 0x80;
			if (cw) data |= 0x100;
			if (cr) data |= 0x200;
			if ((mTransferMode == 2 && !mFifo.Empty) || (mTransferMode == 3 && !mFifo.Full)) data |= 0x400;
			if (((mCaptureAddress >> 9) & 1) != 0) data |= 0x800;
			return data;
		}

		if (address == 0x1f801db0) return mCdVolume[0];
		if (address == 0x1f801db2) return mCdVolume[1];
		if (address == 0x1f801db4) return mExtVolume[0];
		if (address == 0x1f801db6) return mExtVolume[1];
		if (address == 0x1f801db8) return mCurrentVolume[0];
		if (address == 0x1f801dba) return mCurrentVolume[1];

		if (address >= 0x1f801dbc && address <= 0x1f801dbf) return mUnknown1dbc[(address - 0x1f801dbc) >> 1];
		if (address >= 0x1f801dc0 && address <= 0x1f801dfe && (address & 1) == 0) return mRv[(address - 0x1f801dc0) >> 1];

		v = (address >> 2) & 31;
		if ((address & 0x1fffff83) == 0x1f801e00 && v < 24) return mVoice[v].currentVolume[0];
		if ((address & 0x1fffff83) == 0x1f801e02 && v < 24) return mVoice[v].currentVolume[1];

		if (address >= 0x1f801e60 && address <= 0x1f801e7f) return mUnknown1e60[(address - 0x1f801e60) >> 1];
		if (address >= 0x1f801e80 && address <= 0x1f801fff) return 0xffff;
		return data;
	}

	public override void WriteHalf(uint32 address, uint32 value)
	{
		uint32 data = value & 0xffff;
		uint32 v = (address >> 4) & 31;

		if ((address & 0x1ffffe0f) == 0x1f801c00 && v < 24) { mVoice[v].volume[0].WriteReg(data); mVoice[v].volume[0].ResetSweep(); return; }
		if ((address & 0x1ffffe0f) == 0x1f801c02 && v < 24) { mVoice[v].volume[1].WriteReg(data); mVoice[v].volume[1].ResetSweep(); return; }
		if ((address & 0x1ffffe0f) == 0x1f801c04 && v < 24) { mVoice[v].sampleRate = data; return; }
		if ((address & 0x1ffffe0f) == 0x1f801c06 && v < 24) { mVoice[v].startAddress = (data << 3) & 0x7ffff; return; }
		if ((address & 0x1ffffe0f) == 0x1f801c08 && v < 24)
		{
			let vo = mVoice[v];
			vo.sustainLevel = data & 15;
			vo.decayRate = (data >> 4) & 15;
			vo.attackRate = (data >> 8) & 0x7f;
			vo.attackExponential = ((data >> 15) & 1) != 0;
			vo.UpdateEnvelope();
			return;
		}
		if ((address & 0x1ffffe0f) == 0x1f801c0a && v < 24)
		{
			let vo = mVoice[v];
			vo.releaseRate = data & 31;
			vo.releaseExponential = ((data >> 5) & 1) != 0;
			vo.sustainRate = (data >> 6) & 0x7f;
			vo.sustainUnknown = ((data >> 13) & 1) != 0;
			vo.sustainDecrease = ((data >> 14) & 1) != 0;
			vo.sustainExponential = ((data >> 15) & 1) != 0;
			vo.UpdateEnvelope();
			return;
		}
		if ((address & 0x1ffffe0f) == 0x1f801c0c && v < 24) { mVoice[v].volumeAdsr = (int16)data; return; }
		if ((address & 0x1ffffe0f) == 0x1f801c0e && v < 24)
		{
			mVoice[v].repeatAddress = (data << 3) & 0x7ffff;
			mVoice[v].ignoreLoopAddress = true;
			return;
		}

		if (address == 0x1f801d80) { mVolume[0].WriteReg(data); mVolume[0].ResetSweep(); return; }
		if (address == 0x1f801d82) { mVolume[1].WriteReg(data); mVolume[1].ResetSweep(); return; }
		if (address == 0x1f801d84) { mVLout = data; return; }
		if (address == 0x1f801d86) { mVRout = data; return; }

		if (address >= 0x1f801d88 && address <= 0x1f801d9e && (address & 1) == 0)
		{
			int reg = (int)((address - 0x1f801d88) >> 1);
			int group = reg >> 1;
			int first = (reg & 1) != 0 ? 16 : 0;
			int count = (reg & 1) != 0 ? 8 : 16;
			for (int i < count)
			{
				let vo = mVoice[first + i];
				bool bit = ((data >> i) & 1) != 0;
				switch (group)
				{
				case 0: vo.kon = bit;
				case 1: vo.koff = bit;
				case 2: vo.pmon = bit;
				case 3: vo.non = bit;
				case 4: vo.eon = bit;
				case 5: vo.endx = bit;
				}
			}
			return;
		}

		if (address == 0x1f801da2)
		{
			mMBase = data;
			mBaseAddress = (data << 2) & 0x3ffff;
			mCurrentAddress = (data << 2) & 0x3ffff;
			return;
		}
		if (address == 0x1f801da4) { mIrqAddress = data; return; }
		if (address == 0x1f801da6)
		{
			mTransferAddress = data;
			mTransferCurrent = (data << 3) & 0x7ffff;
			return;
		}
		if (address == 0x1f801da8)
		{
			if (!mFifo.Full) mFifo.Write((uint16)data);
			return;
		}

		if (address == 0x1f801daa)
		{
			mCdEnable = (data & 1) != 0;
			mExtEnable = (data & 2) != 0;
			mCdReverb = (data & 4) != 0;
			mExtReverb = (data & 8) != 0;
			uint32 newMode = (data >> 4) & 3;
			if (mTransferMode != newMode) mTransferRequest = newMode == 2 && mFifo.Empty;
			mTransferMode = newMode;
			mIrqEnable = (data & 0x40) != 0;
			mRvEnable = (data & 0x80) != 0;
			mNoiseStep = (data >> 8) & 3;
			mNoiseShift = (data >> 10) & 15;
			mMasterUnmute = (data & 0x4000) != 0;
			mMasterEnable = (data & 0x8000) != 0;

			if (mTransferMode == 0) mFifo.Flush();
			if (mTransferMode == 1) FifoWriteManual();
			if (!mIrqEnable)
			{
				mIrqFlag = false;
				mSys.mInterrupt.Lower((uint32)Interrupt.Src.SPU);
			}
			return;
		}
		if (address == 0x1f801dac)
		{
			mTransferUnknown0 = (data & 1) != 0;
			mTransferType = (data >> 1) & 7;
			mTransferUnknown4 = (data >> 4) & 0xfff;
			return;
		}
		if (address == 0x1f801dae) return;

		if (address == 0x1f801db0) { mCdVolume[0] = data; return; }
		if (address == 0x1f801db2) { mCdVolume[1] = data; return; }
		if (address == 0x1f801db4) { mExtVolume[0] = data; return; }
		if (address == 0x1f801db6) { mExtVolume[1] = data; return; }
		if (address == 0x1f801db8) { mCurrentVolume[0] = data; return; }
		if (address == 0x1f801dba) { mCurrentVolume[1] = data; return; }

		if (address >= 0x1f801dbc && address <= 0x1f801dbf) { mUnknown1dbc[(address - 0x1f801dbc) >> 1] = (uint16)data; return; }
		if (address >= 0x1f801dc0 && address <= 0x1f801dfe && (address & 1) == 0) { mRv[(address - 0x1f801dc0) >> 1] = (uint16)data; return; }

		v = (address >> 2) & 31;
		if ((address & 0x1fffff83) == 0x1f801e00 && v < 24) { mVoice[v].currentVolume[0] = data; return; }
		if ((address & 0x1fffff83) == 0x1f801e02 && v < 24) { mVoice[v].currentVolume[1] = data; return; }

		if (address >= 0x1f801e60 && address <= 0x1f801e7f) { mUnknown1e60[(address - 0x1f801e60) >> 1] = (uint16)data; return; }
	}
}
