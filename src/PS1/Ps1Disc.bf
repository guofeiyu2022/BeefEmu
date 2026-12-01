// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
using System;

namespace BeefEmu.PS1;

class ByteFifo
{
	uint8[] mBuf;
	int mHead, mCount;

	public this(int capacity) { mBuf = new uint8[capacity]; }
	public ~this() { delete mBuf; }

	public int Size => mCount;
	public bool Empty => mCount == 0;
	public bool Full => mCount == mBuf.Count;

	public void Write(uint8 v)
	{
		if (Full) return;
		mBuf[(mHead + mCount) % mBuf.Count] = v;
		mCount++;
	}

	public uint8 Read(uint8 fallback = 0)
	{
		if (mCount == 0) return fallback;
		let v = mBuf[mHead];
		mHead = (mHead + 1) % mBuf.Count;
		mCount--;
		return v;
	}

	public uint8 Peek(int n)
	{
		if (n >= mCount) return 0;
		return mBuf[(mHead + n) % mBuf.Count];
	}

	public void Flush() { mHead = 0; mCount = 0; }
}

class ShortFifo
{
	int16[] mBuf;
	int mHead, mCount;

	public this(int capacity) { mBuf = new int16[capacity]; }
	public ~this() { delete mBuf; }

	public bool Empty => mCount == 0;
	public bool Full => mCount == mBuf.Count;

	public void Write(int16 v)
	{
		if (Full) return;
		mBuf[(mHead + mCount) % mBuf.Count] = v;
		mCount++;
	}

	public int16 Read(int16 fallback = 0)
	{
		if (mCount == 0) return fallback;
		let v = mBuf[mHead];
		mHead = (mHead + 1) % mBuf.Count;
		mCount--;
		return v;
	}

	public void Flush() { mHead = 0; mCount = 0; }
}

// CD-ROM controller (ares ps1/disc).
class Disc : MemDevice
{
	enum ResponseType : uint8 { None, Ready, Complete, Acknowledge, End, Error }
	enum SeekType : uint8 { None, SeekL, SeekP }
	enum PendingOp : uint8 { None, Read, Play }
	enum PlayMode : uint8 { Normal, FastForward, Rewind }

	const uint8 ErrInvalidParameterValue = 0x10;
	const uint8 ErrInvalidParameterCount = 0x20;
	const uint8 ErrInvalidCommand = 0x40;
	const uint8 ErrCannotRespondYet = 0x80;
	const uint8 ErrSeekFailed = 0x04;
	const uint8 ErrDoorOpen = 0x08;

	class Deferred
	{
		public ResponseType type;
		public ByteFifo data = new .(16) ~ delete _;
		public void Clear() { type = .None; data.Flush(); }
	}

	struct Source { public bool enable, flag; }

	Ps1 mSys;
	CdImage mImage;
	public bool mOwnsImage;

	public CdSession Session => mImage.session;
	public bool HasDisc => mImage != null;
	public bool AudioCD => mImage != null && mImage.mAudio;
	public StringView Region => mImage != null ? mImage.mRegion : "";

	// drive
	int32 mLbaCurrent, mLbaRequest;
	bool mLbaPending;
	uint8[2448] mSecData;
	uint8[10] mSecSubq;
	uint16 mSecOffset;
	uint8 mSecTrack;
	bool mModeCdda, mModeAutoPause, mModeReport, mModeXaFilter, mModeIgnore, mModeSectorSize, mModeXaAdpcm;
	uint32 mSpeed; // 0 / 1
	bool mHeaderValid;
	uint32 mHeaderLag;
	bool mStandby;
	uint32 mSeeking, mSeekDelay;
	uint16 mSeekRetries;
	SeekType mSeekType = .None;
	PendingOp mPending = .None;

	// audio
	bool mMute, mMuteAdpcm;
	uint8[4] mVolume, mVolumeLatch;

	// CDDA / CDXA
	PlayMode mPlayMode;
	public int16 mCddaLeft, mCddaRight;
	public int16 mXaLeft, mXaRight;
	uint8 mFilterFile, mFilterChannel;
	bool mMonaural;
	ShortFifo mSamples = new .(4032 * 8) ~ delete _;
	int32[4] mPrevSamples;

	// command
	uint8 mSecondCmd;
	bool mSecondPending;
	int32 mSecondCounter;
	int32 mTransferCounter;
	bool mTransferStarted;
	uint8 mTransferCommand;

	// irq
	Source mIrqReady, mIrqComplete, mIrqAck, mIrqEnd, mIrqError;

	// fifos
	ByteFifo mParam = new .(16) ~ delete _;
	ByteFifo mResponse = new .(16) ~ delete _;
	ByteFifo mData = new .(2340) ~ delete _;
	Deferred mDefReady = new .() ~ delete _;
	Deferred mDefComplete = new .() ~ delete _;
	Deferred mDefAck = new .() ~ delete _;
	int32 mDefCounter;

	// secondary status
	bool mSsrError, mSsrMotorOn = true, mSsrSeekError, mSsrIdError, mSsrShellOpen, mSsrReading, mSsrPlaying;

	// io
	uint32 mIndex;
	bool mSoundMapEnable, mBufReadReq, mBufLoaded, mBufWriteReq;

	int32 mCtrSector, mCtrCdda, mCtrCdxa, mCtrReport;

	public this(Ps1 sys) { mSys = sys; }

	public ~this()
	{
		if (mOwnsImage) delete mImage;
	}

	public bool Insert(StringView cuePath, String error)
	{
		let img = new CdImage();
		if (!img.Load(cuePath, error)) { delete img; return false; }
		if (mOwnsImage) delete mImage;
		mImage = img;
		mOwnsImage = true;
		mSsrMotorOn = true;
		mSsrShellOpen = false;
		return true;
	}

	// ---- status helpers ----
	uint8 Status()
	{
		uint8 d = 0;
		if (mSsrError) d |= 1;
		if (mSsrMotorOn) d |= 2;
		if (mSsrSeekError) d |= 4;
		if (mSsrIdError) d |= 8;
		if (mSsrShellOpen) d |= 0x10;
		if (mSsrReading) d |= 0x20;
		if (mSeeking != 0 && mSeekDelay == 0) d |= 0x40;
		if (mSsrPlaying) d |= 0x80;
		return d;
	}

	uint8 Mode()
	{
		uint8 m = 0;
		if (mModeCdda) m |= 1;
		if (mModeAutoPause) m |= 2;
		if (mModeReport) m |= 4;
		if (mModeXaFilter) m |= 8;
		if (mModeIgnore) m |= 0x10;
		if (mModeSectorSize) m |= 0x20;
		if (mModeXaAdpcm) m |= 0x40;
		if (mSpeed != 0) m |= 0x80;
		return m;
	}

	bool IrqPending() => mIrqReady.flag || mIrqComplete.flag || mIrqAck.flag || mIrqEnd.flag || mIrqError.flag;

	void IrqPoll()
	{
		uint32 flags = mIrqError.flag ? 5 : mIrqEnd.flag ? 4 : mIrqAck.flag ? 3 : mIrqComplete.flag ? 2 : mIrqReady.flag ? 1 : 0;
		uint32 mask = (mIrqReady.enable ? 1U : 0) | (mIrqComplete.enable ? 2U : 0) | (mIrqAck.enable ? 4U : 0);
		mSys.mInterrupt.Drive((uint32)Interrupt.Src.CDROM, (flags & mask) != 0);
	}

	void SetIrqFlag(ResponseType type)
	{
		switch (type)
		{
		case .Ready: mIrqReady.flag = true;
		case .Complete: mIrqComplete.flag = true;
		case .Acknowledge: mIrqAck.flag = true;
		case .End: mIrqEnd.flag = true;
		case .Error: mIrqError.flag = true;
		default:
		}
	}

	void Defer(Deferred slot, ResponseType type, Span<uint8> response)
	{
		slot.type = type;
		slot.data.Flush();
		for (let n in response) slot.data.Write(n);
	}

	void QueueResponse(ResponseType type, params Span<uint8> response)
	{
		if (IrqPending())
		{
			switch (type)
			{
			case .Ready: if (mDefReady.type == .None) Defer(mDefReady, type, response);
			case .Complete: Defer(mDefComplete, type, response);
			case .Acknowledge, .End, .Error: Defer(mDefAck, type, response);
			default:
			}
			return;
		}
		mResponse.Flush();
		for (let n in response) mResponse.Write(n);
		SetIrqFlag(type);
		IrqPoll();
	}

	bool DeliverDeferred(Deferred slot)
	{
		if (slot.type == .None) return false;
		mResponse.Flush();
		let count = slot.data.Size;
		for (int i < count) mResponse.Write(slot.data.Read(0));
		let type = slot.type;
		slot.type = .None;
		SetIrqFlag(type);
		IrqPoll();
		return true;
	}

	void FlushDeferredResponse()
	{
		if (IrqPending()) return;
		if (mDefCounter > 0) return;
		if (DeliverDeferred(mDefAck)) return;
		if (DeliverDeferred(mDefComplete)) return;
		DeliverDeferred(mDefReady);
	}

	void Error(uint8 code)
	{
		mSsrError = true;
		QueueResponse(.Error, Status(), code);
	}

	void Ack()
	{
		mSsrError = false;
		mSsrSeekError = false;
		QueueResponse(.Acknowledge, Status());
	}

	// ---- DMA ----
	public bool CanReadDMA() => mBufReadReq && mBufLoaded && !mData.Empty;

	public uint32 ReadDMA()
	{
		uint32 data = 0;
		data |= (uint32)mData.Read(0) << 0;
		data |= (uint32)mData.Read(0) << 8;
		data |= (uint32)mData.Read(0) << 16;
		data |= (uint32)mData.Read(0) << 24;
		return data;
	}

	// ---- bus ----
	public override uint32 ReadByte(uint32 address)
	{
		uint32 data = 0;
		if (address == 0x1f801800)
		{
			data = mIndex & 3;
			if (!mSamples.Empty) data |= 4;
			if (mParam.Empty) data |= 8;
			if (!mParam.Full) data |= 0x10;
			if (!mResponse.Empty) data |= 0x20;
			if (mBufReadReq && mBufLoaded && !mData.Empty) data |= 0x40;
			if (mTransferStarted) data |= 0x80;
			return data;
		}
		if (address == 0x1f801801)
		{
			data = mResponse.Read(0);
			if (mResponse.Empty) FlushDeferredResponse();
			return data;
		}
		if (address == 0x1f801802) return mData.Read(0);
		if (address == 0x1f801803 && (mIndex == 0 || mIndex == 2))
		{
			data = (mIrqReady.enable ? 1U : 0) | (mIrqComplete.enable ? 2U : 0) | (mIrqAck.enable ? 4U : 0)
				| (mIrqEnd.enable ? 8U : 0) | (mIrqError.enable ? 0x10U : 0) | 0xe0;
			return data;
		}
		if (address == 0x1f801803 && (mIndex == 1 || mIndex == 3))
		{
			uint32 flags = 0;
			if (mIrqError.flag) flags = 5;
			if (mIrqEnd.flag) flags = 4;
			if (mIrqAck.flag) flags = 3;
			if (mIrqComplete.flag) flags = 2;
			if (mIrqReady.flag) flags = 1;
			return flags | 0xe0;
		}
		return 0;
	}

	public override uint32 ReadHalf(uint32 address) => 0;
	public override uint32 ReadWord(uint32 address) => 0;

	public override void WriteByte(uint32 address, uint32 value)
	{
		uint8 data = (uint8)value;
		if (address == 0x1f801800) { mIndex = data & 3; return; }

		if (address == 0x1f801801)
		{
			if (mIndex == 0)
			{
				if (!mTransferStarted) { mTransferStarted = true; mTransferCounter = 40000; }
				mTransferCommand = data;
				mSsrError = false;
			}
			else if (mIndex == 3) mVolumeLatch[3] = data;
			return;
		}

		if (address == 0x1f801802)
		{
			if (mIndex == 0) { if (!mParam.Full) mParam.Write(data); }
			else if (mIndex == 1)
			{
				mIrqReady.enable = (data & 1) != 0;
				mIrqComplete.enable = (data & 2) != 0;
				mIrqAck.enable = (data & 4) != 0;
				mIrqEnd.enable = (data & 8) != 0;
				mIrqError.enable = (data & 16) != 0;
				IrqPoll();
			}
			else if (mIndex == 2) mVolumeLatch[0] = data;
			else mVolumeLatch[2] = data;
			return;
		}

		if (address == 0x1f801803)
		{
			if (mIndex == 0)
			{
				mSoundMapEnable = (data & 0x20) != 0;
				mBufWriteReq = (data & 0x40) != 0;
				mBufReadReq = (data & 0x80) != 0;
				mBufLoaded = (data & 0x80) != 0;
			}
			else if (mIndex == 1)
			{
				uint32 flags = mIrqError.flag ? 5 : mIrqEnd.flag ? 4 : mIrqAck.flag ? 3 : mIrqComplete.flag ? 2 : mIrqReady.flag ? 1 : 0;
				uint32 remaining = flags & ~(uint32)(data & 7);
				bool acknowledged = flags != 0 && remaining == 0;
				mIrqReady.flag = remaining == 1;
				mIrqComplete.flag = remaining == 2;
				mIrqAck.flag = remaining == 3;
				mIrqEnd.flag = remaining == 4;
				mIrqError.flag = remaining == 5;
				if ((data & 0x40) != 0) mParam.Flush();
				IrqPoll();
				if (acknowledged && (mDefAck.type != .None || mDefComplete.type != .None || mDefReady.type != .None))
					mDefCounter = 20000;
				FlushDeferredResponse();
			}
			else if (mIndex == 2) mVolumeLatch[1] = data;
			else
			{
				mMuteAdpcm = (data & 1) != 0;
				if ((data & 0x20) != 0)
					for (int i < 4) mVolume[i] = mVolumeLatch[i];
			}
		}
	}

	public override void WriteHalf(uint32 address, uint32 data) {}
	public override void WriteWord(uint32 address, uint32 data) {}

	// ---- drive ----
	uint32 Distance()
	{
		double a = mLbaCurrent, b = mLbaRequest;
		double d = a > b ? a - b : b - a;
		// SetLoc 90:00:00..99:59:74 gives LBAs below -150: ares takes sqrt of a negative number (NaN), and casting
		// NaN to an integer raises FE_INVALID on the host. Clamp to the start of the lead-in pregap instead.
		double r = Math.Abs(Math.Sqrt(Math.Max(b + 150.0, 0.0)) - Math.Sqrt(Math.Max(a + 150.0, 0.0)));
		double t = 3.0 + r * 0.20 + Math.Sqrt(r) * 2.5 + d / 60000.0;
		t *= 0.5;
		if (!(t >= 1.0)) t = 1.0;
		if (t > 150.0) t = 150.0;
		return (uint32)t << (int32)mSpeed;
	}

	void UpdateSubQ()
	{
		uint8[12] q = default;
		if (!mImage.GetQ(mLbaCurrent, &q[0])) return;
		for (int i < 10) mSecSubq[i] = q[i];
	}

	void UpdateHeader(int32 targetIn)
	{
		int32 target = targetIn < -150 ? -150 : targetIn;
		mImage.FillSector(target, &mSecData[0]);
	}

	void DriveClockSector()
	{
		if (mImage == null) return;
		if (mSeeking != 0 || mSsrReading) mSsrMotorOn = true;
		if (mSeekDelay != 0) { mSeekDelay--; return; }

		UpdateSubQ();

		if (mSeeking != 0)
		{
			mHeaderValid = false;
			mHeaderLag = 0;
			if (--mSeeking != 0)
			{
				// aim to arrive a little early
				int32 distance = mLbaRequest - mLbaCurrent - 25;
				int32 remaining = (int32)mSeeking;
				if (distance != 0)
				{
					int32 step = distance > 0 ? (distance + remaining - 1) / remaining : (distance - remaining + 1) / remaining;
					if (distance > 0) mLbaCurrent += Math.Min(step, distance);
					else mLbaCurrent += Math.Max(step, distance);
				}
				return;
			}

			if (mSeekType == .SeekL)
			{
				mLbaCurrent = mLbaRequest;
				UpdateSubQ();
			}

			if (mSeekType != .None)
			{
				let target = mLbaRequest;
				let session = mImage.session;
				bool beyondDisc = target < -150 || target > session.leadOutLba + CdSession.LeadOutSectors;
				bool inDataTrack = false;
				if (!beyondDisc)
				{
					int tid = session.InTrack(target);
					if (tid != 0) inDataTrack = session.tracks[tid].IsData;
				}
				bool ok = (mSeekType == .SeekP) ? !beyondDisc : (!beyondDisc && inDataTrack);

				if (ok)
				{
					if (mSeekType == .SeekL && inDataTrack)
					{
						mHeaderLag = mPending == .None ? (uint32)((((mCtrSector >> 4) ^ mLbaRequest)) & 3) : 0;
						UpdateHeader(mLbaCurrent - (int32)mHeaderLag);
						mHeaderValid = true;
					}

					if (mPending == .Play)
					{
						mLbaCurrent = mLbaRequest;
						UpdateSubQ();
					}

					mSsrPlaying = false;
					if (mPending == .Read) { mSsrReading = true; mSsrPlaying = false; }
					if (mPending == .Play)
					{
						mSsrReading = true;
						mSsrPlaying = true;
						mPlayMode = .Normal;
						mCtrReport = (int32)(mSys.Frequency / 75);
					}
					if (mPending == .None) QueueResponse(.Complete, Status());

					mPending = .None;
					mSeekType = .None;
					return;
				}

				mSeekRetries++;
				uint32 retryDelay = 1U << (int32)mSpeed;
				uint32 retryLimit = beyondDisc ? 1 : 300;
				if (mSeekRetries > retryLimit)
				{
					mSsrSeekError = true;
					mSsrReading = false;
					mSsrPlaying = false;
					mSeeking = 0;
					mSeekDelay = 0;
					QueueResponse(.Error, Status(), beyondDisc ? ErrInvalidParameterValue : ErrSeekFailed);
					mPending = .None;
					mSeekType = .None;
					mStandby = false;
					return;
				}
				mSeeking = retryDelay;
				return;
			}
			return;
		}

		if (mSsrReading)
		{
			mHeaderLag = 0;
			mImage.FillSector(mLbaCurrent++, &mSecData[0]);

			mSecTrack = (uint8)mImage.session.InTrack(mLbaCurrent);
			mSecOffset = 0;
			mHeaderValid = !mSsrPlaying;

			if (mSsrPlaying)
			{
				if (mPlayMode == .FastForward)
				{
					int32 end = 0;
					int tid = mImage.session.InTrack(mLbaCurrent);
					if (tid != 0)
					{
						let t = ref mImage.session.tracks[tid];
						if (t.lastIndex >= 0 && t.has[t.lastIndex]) end = t.end[t.lastIndex];
					}
					mLbaCurrent = Math.Min(end, mLbaCurrent + 10);
				}
				if (mPlayMode == .Rewind)
				{
					int32 start = 0;
					int tid = mImage.session.InTrack(mLbaCurrent);
					if (tid != 0)
					{
						let t = ref mImage.session.tracks[tid];
						if (t.has[1]) start = t.lba[1];
					}
					mLbaCurrent = Math.Max(start, mLbaCurrent - 10);
				}
				return; // CDDA::clockSector does nothing
			}

			if (mSecData[15] == 0x02)
			{
				bool xaAudio = (mSecData[18] & 0x44) == 0x44;
				if (xaAudio && mModeXaFilter)
				{
					if (mSecData[16] != mFilterFile) return;
					if (mSecData[17] != mFilterChannel) return;
				}
				if (mModeXaAdpcm && xaAudio)
				{
					XaClockSector();
					return;
				}
				if (mModeXaFilter && xaAudio) return;
			}

			// any remaining FIFO data is lost if a new sector is clocked before the CPU read it all
			mData.Flush();
			mBufLoaded = false;

			if (!mModeSectorSize)
				for (int i < 2048) mData.Write(mSecData[24 + i]);
			else
				for (int i < 2340) mData.Write(mSecData[12 + i]);

			QueueResponse(.Ready, Status());
		}
		else if (mHeaderLag != 0)
		{
			mHeaderLag--;
			UpdateHeader(mLbaCurrent - (int32)mHeaderLag);
		}
	}

	// ---- CDDA ----
	static int16 Clamp16(int32 v) => (int16)(v < -32768 ? -32768 : v > 32767 ? 32767 : v);

	void CddaClockSample()
	{
		int32 left = 0, right = 0;
		bool isData = true;
		if (mImage != null)
		{
			CdTrack* t;
			if (mImage.session.Track(mSecTrack, out t)) isData = t.IsData;
		}
		// ares reads sector.data[offset++] unchecked; when no new sector arrives in time (seeking, seek retries, a
		// speed change mid-sector) offset runs past the 2352 audio bytes. Play silence instead of reading past the end.
		if (mSsrReading && mSsrPlaying && !isData && mSecOffset <= 2352 - 4)
		{
			left |= (int32)mSecData[mSecOffset++];
			left |= (int32)mSecData[mSecOffset++] << 8;
			right |= (int32)mSecData[mSecOffset++];
			right |= (int32)mSecData[mSecOffset++] << 8;
			left = (int16)left;
			right = (int16)right;
		}
		if (mMute) { mCddaLeft = 0; mCddaRight = 0; }
		else
		{
			mCddaLeft = Clamp16(((left * (int32)mVolume[0]) >> 7) + ((right * (int32)mVolume[2]) >> 7));
			mCddaRight = Clamp16(((left * (int32)mVolume[1]) >> 7) + ((right * (int32)mVolume[3]) >> 7));
		}
	}

	// ---- CDXA ----
	void XaClockSector()
	{
		uint8 codingInfo = mSecData[19];
		bool stereo = (codingInfo & 1) != 0;
		bool halfRate = (codingInfo & 4) != 0;
		bool is8 = (codingInfo & 16) != 0;
		DecodeAdpcm(stereo, is8, halfRate);
		mMonaural = !stereo;
	}

	void XaClockSample()
	{
		int32 left, right;
		if (mMonaural) { left = mSamples.Read(0); right = left; }
		else { left = mSamples.Read(0); right = mSamples.Read(0); }
		if (mMute || mMuteAdpcm) { mXaLeft = 0; mXaRight = 0; }
		else
		{
			mXaLeft = Clamp16(((left * (int32)mVolume[0]) >> 7) + ((right * (int32)mVolume[2]) >> 7));
			mXaRight = Clamp16(((left * (int32)mVolume[1]) >> 7) + ((right * (int32)mVolume[3]) >> 7));
		}
	}

	void DecodeAdpcm(bool stereo, bool is8, bool halfRate)
	{
		const int Blocks = 18;
		const int BlockSize = 128;
		let samplesPerBlock = 28 * (is8 ? 4 : 8);
		int16[28 * 8] output = default;
		for (int block < Blocks)
		{
			DecodeBlock(stereo, is8, &output[0], (uint16)(24 + block * BlockSize));
			for (int i < samplesPerBlock)
			{
				let s = output[i];
				if (!mSamples.Full) mSamples.Write(s);
				if (halfRate && !mSamples.Full) mSamples.Write(s);
			}
		}
	}

	void DecodeBlock(bool stereo, bool is8, int16* output, uint16 address)
	{
		int32[4] filterPositive = .(0, 60, 115, 98);
		int32[4] filterNegative = .(0, 0, -52, -55);
		let blocks = is8 ? 4 : 8;
		const int WordsPerBlock = 28;

		for (int block < blocks)
		{
			uint8 header = mSecData[address + 4 + block];
			int shift = (header & 0x0f) > 12 ? 9 : (header & 0x0f);
			int filter = (header & 0x30) >> 4;
			int32 positive = filterPositive[filter];
			int32 negative = filterNegative[filter];
			int index = stereo ? (block >> 1) * (WordsPerBlock << 1) + (block & 1) : block * WordsPerBlock;

			for (int word < WordsPerBlock)
			{
				uint32 data = 0;
				data |= (uint32)mSecData[address + 16 + word * 4 + 0] << 0;
				data |= (uint32)mSecData[address + 16 + word * 4 + 1] << 8;
				data |= (uint32)mSecData[address + 16 + word * 4 + 2] << 16;
				data |= (uint32)mSecData[address + 16 + word * 4 + 3] << 24;

				uint32 nibble = is8 ? ((data >> (int32)(block * 8)) & 0xff) : ((data >> (int32)(block * 4)) & 0x0f);
				int16 sample = is8 ? (int16)((int16)(nibble << 8) >> shift) : (int16)((int16)(nibble << 12) >> shift);

				int32* previous = stereo ? &mPrevSamples[(block & 1) * 2] : &mPrevSamples[0];
				int32 interpolated = (int32)sample + ((previous[0] * positive) + (previous[1] * negative) + 32) / 64;
				previous[1] = previous[0];
				previous[0] = interpolated;

				output[index] = Clamp16(interpolated);
				index += stereo ? 2 : 1;
			}
		}
	}

	// ---- scheduling ----
	public void Step(uint32 clocks)
	{
		if (mDefCounter > 0) mDefCounter -= Math.Min(mDefCounter, (int32)clocks);
		FlushDeferredResponse();

		mCtrSector += (int32)clocks;
		int32 sectorPeriod = (int32)(451584U >> (int32)mSpeed);
		if (mCtrSector >= sectorPeriod)
		{
			mCtrSector -= sectorPeriod;
			DriveClockSector();
		}

		mCtrCdda += (int32)clocks;
		while (mCtrCdda >= 768) { mCtrCdda -= 768; CddaClockSample(); }

		mCtrCdxa += (int32)clocks;
		while (mCtrCdxa >= 896) { mCtrCdxa -= 896; XaClockSample(); }

		if (mTransferStarted && !IrqPending() && mDefAck.type == .None && mDefComplete.type == .None && mDefReady.type == .None)
		{
			mTransferCounter -= (int32)clocks;
			if (mTransferCounter <= 0)
			{
				mTransferCounter = 0;
				mTransferStarted = false;
				ExecuteCommand(mTransferCommand);
			}
		}

		if (mSecondPending && mSecondCounter > 0)
		{
			mSecondCounter -= (int32)clocks;
			if (mSecondCounter <= 0)
			{
				mSecondCounter = 0;
				mSecondPending = false;
				ExecuteSecondResponse(mSecondCmd);
			}
		}

		if (mModeReport && mSsrPlaying && mImage != null) // Play is accepted without a disc
		{
			mCtrReport -= (int32)clocks;
			if (mCtrReport <= 0)
			{
				mCtrReport += (int32)(mSys.Frequency / 75);

				int32 lba = mLbaCurrent;
				int32 lbaTrack = 0;
				int inTrack = 0, inIndex = 0;
				let session = mImage.session;
				inTrack = session.InTrack(lba);
				if (inTrack != 0)
				{
					let t = ref session.tracks[inTrack];
					let ix = t.InIndex(lba);
					if (ix >= 0)
					{
						inIndex = ix;
						if (t.has[1]) lbaTrack = t.lba[1];
					}
				}

				let amsf = CdMsf.FromABA(lba + 150);
				let rmsf = CdMsf.FromLBA(lba - lbaTrack);
				uint8 frameBCD = CdBcd.Encode(amsf.frame);
				if ((frameBCD & 15) == 0)
				{
					bool relative = (frameBCD & 16) != 0;
					uint8 b3 = !relative ? amsf.minute : rmsf.minute;
					uint8 b4 = !relative ? amsf.second : rmsf.second;
					uint8 b5 = !relative ? amsf.frame : rmsf.frame;
					QueueResponse(.Ready,
						Status(),
						CdBcd.Encode(inTrack),
						CdBcd.Encode(inIndex),
						CdBcd.Encode(b3),
						(uint8)(CdBcd.Encode(b4) | (relative ? 0x80 : 0)),
						CdBcd.Encode(b5),
						0xff,
						(uint8)(0x7f | (relative ? 0x80 : 0)));
				}
			}
		}
	}

	public uint32 NextEvent()
	{
		uint32 next = ~0U;
		void Schedule(int32 clocks)
		{
			let c = (uint32)Math.Max(1, clocks);
			if (c < next) next = c;
		}

		if (mDefCounter > 0) Schedule(mDefCounter);
		if (mTransferStarted && mTransferCounter > 0) Schedule(mTransferCounter);
		if (mSecondPending && mSecondCounter > 0) Schedule(mSecondCounter);
		if (mSsrReading || mSsrPlaying || mSeeking != 0 || mSeekDelay != 0 || mHeaderLag != 0)
			Schedule((int32)(451584U >> (int32)mSpeed) - mCtrSector);
		if (mSsrPlaying) Schedule(768 - mCtrCdda);
		if (!mSamples.Empty) Schedule(896 - mCtrCdxa);
		if (mModeReport && mSsrPlaying) Schedule(mCtrReport);
		return next == ~0U ? 0 : next;
	}

	public void Power(bool reset)
	{
		mLbaCurrent = 0;
		mLbaRequest = 0;
		mLbaPending = false;
		mSecData = default;
		mSecSubq = default;
		mSecOffset = 0;
		mModeCdda = false; mModeAutoPause = false; mModeReport = false; mModeXaFilter = false;
		mModeIgnore = false; mModeSectorSize = false; mModeXaAdpcm = false; mSpeed = 0;
		mSeeking = 0;
		mSeekDelay = 0;
		mSeekRetries = 0;
		mSeekType = .None;
		mPending = .None;
		mHeaderValid = false;
		mHeaderLag = 0;
		mStandby = false;
		mMute = false;
		mMuteAdpcm = false;
		mVolume = .(0x80, 0x00, 0x00, 0x80);
		mVolumeLatch = mVolume;
		mPlayMode = .Normal;
		mCddaLeft = 0; mCddaRight = 0;
		mFilterFile = 0; mFilterChannel = 0;
		mXaLeft = 0; mXaRight = 0;
		mMonaural = false;
		mSamples.Flush();
		mPrevSamples = default;
		mSecondCmd = 0; mSecondPending = false; mSecondCounter = 0;
		mTransferCounter = 0; mTransferStarted = false; mTransferCommand = 0;
		mIrqReady = default; mIrqComplete = default; mIrqAck = default; mIrqEnd = default; mIrqError = default;
		mParam.Flush();
		mResponse.Flush();
		mData.Flush();
		mBufLoaded = false;
		mDefReady.Clear(); mDefComplete.Clear(); mDefAck.Clear();
		mDefCounter = 0;
		mSsrError = false; mSsrMotorOn = true; mSsrSeekError = false; mSsrIdError = false;
		mSsrShellOpen = false; mSsrReading = false; mSsrPlaying = false;
		mIndex = 0; mSoundMapEnable = false; mBufReadReq = false; mBufLoaded = false; mBufWriteReq = false;
		mCtrSector = 0; mCtrCdda = 0; mCtrCdxa = 0; mCtrReport = 0;
	}

	// ---- commands ----
	void ExecuteCommand(uint8 op)
	{
		switch (op)
		{
		case 0x00: CmdInvalid();
		case 0x01: CmdNop();
		case 0x02: CmdSetLoc();
		case 0x03: CmdPlay();
		case 0x04: mPlayMode = .FastForward; Ack();
		case 0x05: mPlayMode = .Rewind; Ack();
		case 0x06: CmdReadN();
		case 0x07: CmdStandby();
		case 0x08: CmdStop();
		case 0x09: CmdPause();
		case 0x0a: CmdInit();
		case 0x0b: mMute = true; Ack();
		case 0x0c: mMute = false; Ack();
		case 0x0d: mFilterFile = mParam.Read(0); mFilterChannel = mParam.Read(0); Ack();
		case 0x0e: CmdSetMode();
		case 0x0f: QueueResponse(.Acknowledge, Status(), Mode(), 0, mFilterFile, mFilterChannel);
		case 0x10: CmdGetlocL();
		case 0x11: CmdGetlocP();
		case 0x12: CmdSetSession();
		case 0x13: CmdGetTN();
		case 0x14: CmdGetTD();
		case 0x15: CmdSeek(.SeekL);
		case 0x16: CmdSeek(.SeekP);
		case 0x17, 0x18: CmdInvalid();
		case 0x19: CmdTest();
		case 0x1a: CmdGetID();
		case 0x1b: CmdReadN();
		case 0x1e: CmdReadToc();
		default: if (op >= 0x20) CmdInvalid();
		}
		mParam.Flush();
	}

	void ExecuteSecondResponse(uint8 op)
	{
		switch (op)
		{
		case 0x07:
			mSsrMotorOn = true;
			QueueResponse(.Complete, Status());
		case 0x08:
			mSsrMotorOn = false;
			mSsrPlaying = false;
			mLbaCurrent = 0;
			mHeaderValid = false;
			QueueResponse(.Complete, Status());
		case 0x09, 0x0a:
			QueueResponse(.Complete, Status());
		case 0x12, 0x1e:
			Ack();
		case 0x1a:
			let region = Region;
			bool ntscJ = mSys.mNtscJ, pal = mSys.mPal, ntscU = !ntscJ && !pal;
			if (!HasDisc)
			{
				mSsrIdError = true;
				QueueResponse(.Error, 0x40, 0, 0, 0, 0, 0, 0, 0);
			}
			else if (region.Contains("NTSC-J") && ntscJ)
			{
				mSsrIdError = false;
				QueueResponse(.Complete, Status(), 0x00, 0x20, 0x00, 0x53, 0x43, 0x45, 0x49);
			}
			else if (region.Contains("NTSC-U") && ntscU)
			{
				mSsrIdError = false;
				QueueResponse(.Complete, Status(), 0x00, 0x20, 0x00, 0x53, 0x43, 0x45, 0x41);
			}
			else if (region.Contains("PAL") && pal)
			{
				mSsrIdError = false;
				QueueResponse(.Complete, Status(), 0x00, 0x20, 0x00, 0x53, 0x43, 0x45, 0x45);
			}
			else if (AudioCD)
			{
				mSsrIdError = true;
				QueueResponse(.Error, 0x90, 0, 0, 0, 0, 0, 0, 0);
			}
			else
			{
				mSsrIdError = true;
				QueueResponse(.Error, 0x80, 0x20, 0, 0, 0, 0, 0, 0);
			}
		default:
		}
	}

	void CmdInvalid() { Error(ErrInvalidCommand); }

	void CmdTest()
	{
		if (mParam.Empty) { Error(ErrInvalidParameterCount); return; }
		uint8 sub = mParam.Read(0);
		switch (sub)
		{
		case 0x00:
			if (!mParam.Empty) { Error(ErrInvalidParameterCount); break; }
			mSsrMotorOn = true;
			Ack();
		case 0x04: Ack();
		case 0x05: QueueResponse(.Acknowledge, 0, 0);
		case 0x20:
			if (!mParam.Empty) { Error(ErrInvalidParameterCount); break; }
			QueueResponse(.Acknowledge, 0x95, 0x05, 0x16, 0xC1);
		default:
			Error(mParam.Empty ? ErrInvalidParameterValue : ErrInvalidParameterCount);
		}
	}

	void CmdNop()
	{
		if (!mParam.Empty) { Error(ErrInvalidParameterCount); return; }
		Ack();
		mSsrShellOpen = !HasDisc;
	}

	void CmdSetLoc()
	{
		if (mParam.Size != 3) { Error(ErrInvalidParameterCount); return; }
		for (int n < 3)
			if (!CdBcd.Valid(mParam.Peek(n))) { Error(ErrInvalidParameterValue); return; }
		int minute = CdBcd.Decode(mParam.Read(0));
		int second = CdBcd.Decode(mParam.Read(0));
		int frame = CdBcd.Decode(mParam.Read(0));
		if (minute > 99 || second > 59 || frame > 74) { Error(ErrInvalidParameterValue); return; }
		Ack();
		mLbaRequest = CdMsf.ToLBA(minute, second, frame);
		mLbaPending = true;
	}

	void BeginSeek(SeekType type, PendingOp op)
	{
		mSeekType = type;
		mPending = op;
		mSeekRetries = 0;
		mSeeking = Distance();
		mSeekDelay = Math.Max(mSeekDelay, 3U << (int32)mSpeed);
	}

	void CmdPlay()
	{
		bool hasTrack = false;
		uint8 trackID = 0;
		if (mParam.Size != 0)
		{
			trackID = mParam.Read(0);
			hasTrack = true;
			if (mParam.Size != 0) { Error(ErrInvalidParameterCount); return; }
		}

		if (hasTrack && trackID != 0)
		{
			CdTrack* t;
			if (HasDisc && mImage.session.Track(CdBcd.Decode(trackID), out t) && t.has[1])
			{
				mLbaRequest = t.lba[1];
				mLbaPending = false;
			}
			else { Error(ErrInvalidParameterValue); return; }

			mSsrReading = false;
			mSsrPlaying = false;
			BeginSeek(.SeekP, .Play);
			Ack();
			return;
		}

		if (mLbaPending)
		{
			mSsrReading = false;
			mSsrPlaying = false;
			BeginSeek(.SeekP, .Play);
			mLbaPending = false;
			Ack();
			return;
		}

		mSsrReading = true;
		mSsrPlaying = true;
		mPlayMode = .Normal;
		mCtrReport = (int32)(mSys.Frequency / 75);
		Ack();
	}

	void CmdReadN()
	{
		Ack();
		if (!mLbaPending && ((!mSsrPlaying && mSsrReading) || mPending == .Read)) return;
		if (!mLbaPending) mLbaRequest = mLbaCurrent;
		mSsrReading = false;
		mSsrPlaying = false;
		BeginSeek(.SeekL, .Read);
		mLbaPending = false;
	}

	void CmdStandby()
	{
		if (mSsrMotorOn) { Error(ErrInvalidParameterCount); return; }
		mStandby = true;
		mSecondCmd = 0x07;
		mSecondCounter = 50000;
		mSecondPending = true;
		Ack();
	}

	void CmdStop()
	{
		mStandby = false;
		mSeeking = 0;
		mSeekDelay = 0;
		mSeekType = .None;
		mPending = .None;
		mDefReady.Clear();
		mSsrReading = false;
		mSecondCmd = 0x08;
		mSecondCounter = mSsrMotorOn ? (int32)(mSys.Frequency * 2 / 5) : 50000;
		mSecondPending = true;
		Ack();
	}

	void CmdPause()
	{
		Ack();
		mStandby = false;
		mDefReady.Clear();
		mSsrReading = false;
		mSsrPlaying = false;
		mSecondCmd = 0x09;
		mSecondCounter = (int32)(mSys.Frequency * (mSpeed != 0 ? 35U : 70U) / 1000);
		mSecondPending = true;
	}

	void CmdInit()
	{
		if (!mParam.Empty) { Error(ErrInvalidParameterCount); return; }
		if (mSecondPending && mSecondCmd == 0x0a) return;

		mSecondCmd = 0x0a;
		mSecondCounter = 4000000;
		mSecondPending = true;
		Ack();

		mModeCdda = false; mModeAutoPause = false; mModeReport = false; mModeXaFilter = false;
		mModeIgnore = false; mModeSectorSize = true; mModeXaAdpcm = false; mSpeed = 0;
		mLbaCurrent = 0; mLbaRequest = 0; mLbaPending = false;
		mStandby = false;
		mSeeking = 0;
		mSeekDelay = 0;
		mSeekType = .None;
		mPending = .None;
		mSeekRetries = 0;
		mDefReady.Clear();
		mDefComplete.Clear();

		mSsrMotorOn = HasDisc;
		mSsrReading = false;
		mSsrPlaying = false;
		mSsrShellOpen = !HasDisc;
	}

	void CmdSetMode()
	{
		if (mParam.Size != 1) { Error(ErrInvalidParameterCount); return; }
		uint8 data = mParam.Read(0);
		uint32 newSpeed = (data >> 7) & 1;
		if (newSpeed != mSpeed) mSeekDelay = 80U << (int32)mSpeed;
		mModeCdda = (data & 1) != 0;
		mModeAutoPause = (data & 2) != 0;
		mModeReport = (data & 4) != 0;
		mModeXaFilter = (data & 8) != 0;
		mModeIgnore = (data & 16) != 0;
		mModeSectorSize = (data & 32) != 0;
		mModeXaAdpcm = (data & 64) != 0;
		mSpeed = newSpeed;
		Ack();
	}

	void CmdGetlocL()
	{
		if (!mParam.Empty) { Error(ErrInvalidParameterCount); return; }
		if (!mHeaderValid) { Error(ErrCannotRespondYet); return; }
		QueueResponse(.Acknowledge, mSecData[12], mSecData[13], mSecData[14], mSecData[15], mSecData[16], mSecData[17], mSecData[18], mSecData[19]);
	}

	void CmdGetlocP()
	{
		if (!HasDisc || mSsrSeekError) { Error(ErrCannotRespondYet); return; }
		QueueResponse(.Acknowledge, mSecSubq[1], mSecSubq[2], mSecSubq[3], mSecSubq[4], mSecSubq[5], mSecSubq[7], mSecSubq[8], mSecSubq[9]);
	}

	void CmdSetSession()
	{
		mParam.Read(0);
		mSecondCmd = 0x12;
		mSecondCounter = 50000;
		mSecondPending = true;
		Ack();
	}

	void CmdGetTN()
	{
		if (!mParam.Empty) { Error(ErrInvalidParameterCount); return; }
		if (!HasDisc) { QueueResponse(.Acknowledge, Status(), 0xff, 0xff); return; }
		QueueResponse(.Acknowledge, Status(), CdBcd.Encode(mImage.session.firstTrack), CdBcd.Encode(mImage.session.lastTrack));
	}

	void CmdGetTD()
	{
		if (mParam.Size != 1) { Error(ErrInvalidParameterCount); return; }
		if (!CdBcd.Valid(mParam.Peek(0))) { Error(ErrInvalidParameterValue); return; }
		int trackID = CdBcd.Decode(mParam.Read(0));
		CdTrack* t = null;
		if (HasDisc) mImage.session.Track(trackID != 0 ? trackID : mImage.session.lastTrack, out t);
		if (t == null || !t.has[1])
		{
			Error(ErrInvalidParameterValue);
			return;
		}
		int32 lba = trackID != 0 ? t.lba[1] : t.end[1];
		let msf = CdMsf.FromABA(lba + 150);
		QueueResponse(.Acknowledge, Status(), CdBcd.Encode(msf.minute), CdBcd.Encode(msf.second));
	}

	void CmdSeek(SeekType type)
	{
		if (!mParam.Empty) { Error(ErrInvalidParameterCount); return; }
		Ack();
		mStandby = true;
		mSsrReading = false;
		mSsrPlaying = false;
		BeginSeek(type, .None);
		mLbaPending = false;
	}

	void CmdGetID()
	{
		if (!mParam.Empty) { Error(ErrInvalidParameterCount); return; }
		mSecondCmd = 0x1a;
		mSecondCounter = 50000;
		mSecondPending = true;
		Ack();
	}

	void CmdReadToc()
	{
		mSecondCmd = 0x1e;
		mSecondCounter = 475000;
		mSecondPending = true;
		Ack();
	}
}
