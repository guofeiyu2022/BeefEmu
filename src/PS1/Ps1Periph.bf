// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
// Port of ares/ps1/peripheral: SIO0 controller/memory card port, digital gamepad, memory card.
using System;
using System.IO;
using System.Collections;

namespace BeefEmu.PS1;

abstract class PeripheralDevice
{
	public virtual void Reset() {}
	public virtual uint32 Acknowledge() => 0;
	public virtual bool Active() => false;
	public virtual uint8 Bus(uint8 data) => 0xff;
}

class DigitalGamepad : PeripheralDevice
{
	enum State : uint8 { Idle, IDLower, IDUpper, DataLower, DataUpper }

	public bool up, down, left, right, cross, circle, square, triangle, l1, l2, r1, r2, select, start;
	State mState;
	bool mActive;

	public override void Reset() { mState = .Idle; mActive = false; }
	public override uint32 Acknowledge() => mState != .Idle ? 338U : 0U;
	public override bool Active() => mActive || mState != .Idle;

	public override uint8 Bus(uint8 input)
	{
		uint32 output = 0xff;
		switch (mState)
		{
		case .Idle:
			if (input != 0x01) { mActive = false; break; }
			output = 0xff;
			mState = .IDLower;
			mActive = true;
		case .IDLower:
			if (input != 0x42) return Invalid();
			output = 0x41;
			mState = .IDUpper;
		case .IDUpper:
			output = 0x5a;
			mState = .DataLower;
		case .DataLower:
			output = 0;
			output |= !select ? 1U : 0;
			output |= 2;
			output |= 4;
			output |= !start ? 8U : 0;
			output |= !(up && !down) ? 0x10U : 0;
			output |= !(right && !left) ? 0x20U : 0;
			output |= !(down && !up) ? 0x40U : 0;
			output |= !(left && !right) ? 0x80U : 0;
			mState = .DataUpper;
		case .DataUpper:
			output = 0;
			output |= !l2 ? 1U : 0;
			output |= !r2 ? 2U : 0;
			output |= !l1 ? 4U : 0;
			output |= !r1 ? 8U : 0;
			output |= !triangle ? 0x10U : 0;
			output |= !circle ? 0x20U : 0;
			output |= !cross ? 0x40U : 0;
			output |= !square ? 0x80U : 0;
			mState = .Idle;
		}
		return (uint8)output;
	}

	uint8 Invalid()
	{
		mState = .Idle;
		mActive = false;
		return 0xff;
	}
}

class MemoryCard : PeripheralDevice
{
	enum State : uint8 { Idle, Select, Active }
	enum Command : uint8 { None, Identify, Read, Write }

	Ps1 mSys;
	public RamBlock mMemory = new .() ~ delete _;
	State mState;
	Command mCommand;
	uint32 mFlag; // bit2 error, bit3 fresh, bit4 unknown
	uint32 mPhase, mChecksum, mResponse, mAddress;
	bool mActive;

	public this(Ps1 sys)
	{
		mSys = sys;
		mMemory.Allocate(128 * 1024);
		Format();
		mFlag = 0;
		mFlag |= 8; // fresh
		mFlag |= 16; // unknown
	}

	// set when the card file exists but is not a raw 128 KiB image (e.g. a .gme with a header, a truncated file):
	// the blank card used instead must never overwrite it
	public bool mSaveBlocked;

	public void Load(StringView path)
	{
		mSaveBlocked = false;
		if (!File.Exists(path)) return;
		var data = scope List<uint8>();
		if ((File.ReadAll(path, data) case .Ok) && (data.Count == 128 * 1024))
		{
			for (int i < data.Count) mMemory.mData[i] = data[i];
			return;
		}
		mSaveBlocked = true;
		Console.WriteLine($"memory card {path}: not a raw 128 KiB image, using a blank card and never saving over it");
	}

	public void Save(StringView path)
	{
		if (mSaveBlocked) return;
		File.WriteAll(path, Span<uint8>(mMemory.mData, 128 * 1024));
	}

	public override void Reset() { mState = .Idle; mActive = false; }

	public override uint32 Acknowledge()
	{
		if (mState == .Idle) return 0;
		return mSys.Frequency * 12 / 1000000 + (mCommand == .Read && mPhase == 7 ? 31000U : 0U);
	}

	public override bool Active() => mActive || mState != .Idle;

	public override uint8 Bus(uint8 input)
	{
		uint32 output = 0xff;

		if (mState == .Idle)
		{
			mCommand = .None;
			mActive = false;
		}

		switch (mCommand)
		{
		case .Identify: return Identify(input);
		case .Read: return ReadOp(input);
		case .Write: return WriteOp(input);
		default: break;
		}

		switch (mState)
		{
		case .Idle:
			if (input != 0x81) break;
			output = 0xff;
			mActive = true;
			mState = .Select;
		case .Select:
			if (input == 'S') { mPhase = 2; mCommand = .Identify; }
			if (input == 'R') { mPhase = 2; mCommand = .Read; }
			if (input == 'W') { mPhase = 2; mCommand = .Write; }

			output = mFlag;
			mFlag &= ~4U;

			if (mCommand == .None) mState = .Idle;
		default: break;
		}

		return (uint8)output;
	}

	uint8 Identify(uint8 input)
	{
		mCommand = .None;
		return 0xff;
	}

	uint8 ReadOp(uint8 input)
	{
		uint32 output = 0xff;
		uint32 p = mPhase++;
		mPhase &= 0xff;

		switch (p)
		{
		case 2: return 0x5a; // ID lower
		case 3: return 0x5d; // ID upper
		case 4: mAddress = (mAddress & 0x00ff) | ((uint32)input << 8); return 0;
		case 5: mAddress = (mAddress & 0xff00) | input; return 0;
		case 6: return 0x5c; // ACK lower
		case 7: return 0x5d; // ACK upper
		case 8: mChecksum = (mAddress >> 8) & 0xff; return (uint8)((mAddress >> 8) & 0xff);
		case 9: mChecksum ^= mAddress & 0xff; return (uint8)(mAddress & 0xff);
		case 138: return (uint8)mChecksum;
		case 139: mState = .Idle; mCommand = .None; return (uint8)'G';
		default: break;
		}
		if (p >= 10 && p <= 137)
		{
			output = mMemory.ReadByte((mAddress & 0xffff) * 128 + (mPhase - 11));
			mChecksum ^= output;
			return (uint8)output;
		}
		return (uint8)output;
	}

	uint8 WriteOp(uint8 input)
	{
		uint32 output = 0xff;
		uint32 p = mPhase++;
		mPhase &= 0xff;

		switch (p)
		{
		case 2: return 0x5a;
		case 3: return 0x5d;
		case 4:
			mAddress = (mAddress & 0x00ff) | ((uint32)input << 8);
			mChecksum = (mAddress >> 8) & 0xff;
			return 0;
		case 5:
			mAddress = (mAddress & 0xff00) | input;
			mChecksum ^= mAddress & 0xff;
			mResponse = (uint32)'G';
			if ((mAddress & 0xffff) >= 1024)
			{
				mFlag |= 4;
				mResponse = 0xff;
			}
			return 0;
		case 134:
			if (mChecksum != input)
			{
				mFlag |= 4;
				mResponse = (uint32)'N';
			}
			return 0;
		case 135: return 0x5c;
		case 136: return 0x5d;
		case 137:
			mFlag &= ~8U;
			mState = .Idle;
			mCommand = .None;
			return (uint8)mResponse;
		default: break;
		}
		if (p >= 6 && p <= 133)
		{
			mMemory.WriteByte((mAddress & 0xffff) * 128 + (mPhase - 7), input);
			mChecksum ^= input;
			return 0;
		}
		return (uint8)output;
	}

	void FillFrame(uint32 address, uint32 value)
	{
		for (uint32 offset = 0; offset < 0x80; offset += 4) mMemory.WriteWord(address + offset, value);
	}

	void Format()
	{
		const uint32 frameSize = 0x80;
		mMemory.Fill(0xffffffff);

		for (uint32 frame < 64)
		{
			uint32 address = frame * frameSize;
			if (frame == 0 || frame == 63)
			{
				// header frame / test frame
				FillFrame(address, 0);
				mMemory.WriteHalf(address + 0x00, 0x434d); // "MC"
				mMemory.WriteByte(address + 0x7f, 0x0e);   // checksum
			}
			else if (frame >= 1 && frame <= 15)
			{
				// directory frame
				FillFrame(address, 0);
				mMemory.WriteByte(address + 0x00, 0xa0);   // free
				mMemory.WriteHalf(address + 0x08, 0xffff); // last block
				mMemory.WriteByte(address + 0x7f, 0xa0);   // checksum
			}
			else if (frame >= 16 && frame <= 35)
			{
				// broken sector list
				FillFrame(address, 0);
				mMemory.WriteWord(address + 0x00, 0xffffffff); // none
				mMemory.WriteHalf(address + 0x08, 0xffff);     // last block
				mMemory.WriteByte(address + 0x7f, 0x00);       // checksum
			}
		}
	}
}

class Peripheral : MemDevice
{
	Ps1 mSys;
	const int32 AckPulseWidth = 96;

	// controller/memory card ports (slot 0 = port 1)
	public PeripheralDevice[2] mController;
	public PeripheralDevice[2] mMemoryCard;

	// io
	uint64 mReceiveData;
	uint32 mReceiveSize;
	bool mTransmitStarted, mTransmitFinished, mAcknowledgeAsserted, mParityError, mInterruptRequest;
	uint32 mBaudrateReloadFactor, mCharacterLength;
	bool mParityEnable, mParityType, mClockOutputPolarity;
	bool mTransmitEnable, mJoyOutput, mReceiveEnable, mUnknownCtrl3, mUnknownCtrl5;
	uint32 mReceiveInterruptMode;
	bool mTransmitInterruptEnable, mReceiveInterruptEnable, mAcknowledgeInterruptEnable, mSlotNumber;
	uint32 mBaudrateReloadValue;
	uint32 mSioMode, mSioControl, mSioInternal, mSioBaudrateReloadValue;
	uint32 mTransmitData, mReceiveShift;
	bool mTransmitPending, mTransmitEnableLatched;
	uint32 mBaudrateTimer, mTransferElapses;
	int32 mAckDelayCounter, mAckAssertCounter;

	public this(Ps1 sys) { mSys = sys; }

	public ~this()
	{
		for (int i < 2) { delete mController[i]; delete mMemoryCard[i]; }
	}

	uint32 BaudrateReload()
	{
		uint32[4] factors = .(1, 1, 16, 64);
		uint32 cyclesPerBit = (mBaudrateReloadValue * factors[mBaudrateReloadFactor]) & ~1U;
		uint32 half = cyclesPerBit >> 1; return half < 1 ? 1U : half;
	}

	uint32 StepBaudrateTimer(uint32 clocks)
	{
		uint32 reload = BaudrateReload();
		if (clocks < mBaudrateTimer)
		{
			mBaudrateTimer -= clocks;
			return 0;
		}
		uint32 past = clocks - mBaudrateTimer;
		mBaudrateTimer = (reload - past % reload) & 0x1fffff;
		return 1 + past / reload;
	}

	void PollInterrupt()
	{
		bool request = mTransmitInterruptEnable && (mTransmitStarted || mTransmitFinished);
		request = request || (mReceiveInterruptEnable && mReceiveSize >= (1U << (int)mReceiveInterruptMode));
		request = request || (mAcknowledgeInterruptEnable && mAcknowledgeAsserted);
		if (request) mInterruptRequest = true;
		mSys.mInterrupt.Drive((uint32)Interrupt.Src.Peripheral, mInterruptRequest);
	}

	static int32 Pending(int32 counter, bool active) => active && counter > 0 ? counter : int32.MaxValue;

	public void Step(uint32 clocksIn)
	{
		var clocks = clocksIn;
		while (clocks > 0)
		{
			int32 a = Pending((int32)mBaudrateTimer, mTransferElapses > 0);
			int32 b2 = Pending(mAckDelayCounter, mTransferElapses == 0);
			int32 c2 = Pending(mAckAssertCounter, true);
			int32 next = Math.Min((int32)clocks, Math.Min(a, Math.Min(b2, c2)));
			uint32 stepClocks = (uint32)next;

			uint32 elapses = StepBaudrateTimer(stepClocks);

			if (mAckAssertCounter > 0)
			{
				mAckAssertCounter -= (int32)stepClocks;
				if (mAckAssertCounter <= 0)
				{
					mAckAssertCounter = 0;
					mAcknowledgeAsserted = false;
				}
			}

			if (mTransferElapses > 0)
			{
				if (elapses != 0 && !mTransmitPending) mTransmitStarted = true;
				mTransferElapses -= Math.Min(mTransferElapses, elapses);
				if (mTransferElapses == 0 && (mJoyOutput || mReceiveEnable))
				{
					uint32 index = Math.Min(mReceiveSize, 7U);
					for (uint32 b = index; b < 8; b++)
					{
						mReceiveData = (mReceiveData & ~(0xffUL << (int)(b * 8))) | ((uint64)(mReceiveShift & 0xff) << (int)(b * 8));
					}
					mReceiveSize = Math.Min(mReceiveSize + 1, 8U);
					mReceiveEnable = false;
				}
				if (mTransferElapses == 0)
				{
					mTransmitFinished = true;
					StartTransfer();
					if (mTransferElapses != 0) mTransmitStarted = true;
				}
			}
			else if (mAckDelayCounter > 0)
			{
				mAckDelayCounter -= (int32)stepClocks;
				if (mAckDelayCounter <= 0)
				{
					mAckDelayCounter = 0;
					mAcknowledgeAsserted = true;
					mAckAssertCounter = AckPulseWidth;
				}
			}

			PollInterrupt();

			clocks -= stepClocks;
		}
	}

	public uint32 NextEvent()
	{
		uint32 next = 0xffffffff;
		if (mTransferElapses != 0)
		{
			next = mBaudrateTimer;
		}
		else if (mAckDelayCounter > 0)
		{
			next = (uint32)mAckDelayCounter;
		}
		if (mAckAssertCounter > 0) next = Math.Min(next, (uint32)mAckAssertCounter);
		if (next == 0xffffffff) return 0; return next < 1 ? 1U : next;
	}

	public void Power(bool reset)
	{
		mReceiveData = 0; mReceiveSize = 0;
		mTransmitStarted = true; mTransmitFinished = true; mAcknowledgeAsserted = false; mParityError = false; mInterruptRequest = false;
		mBaudrateReloadFactor = 0; mCharacterLength = 0; mParityEnable = false; mParityType = false; mClockOutputPolarity = false;
		mTransmitEnable = false; mJoyOutput = false; mReceiveEnable = false; mUnknownCtrl3 = false; mUnknownCtrl5 = false;
		mReceiveInterruptMode = 0; mTransmitInterruptEnable = false; mReceiveInterruptEnable = false;
		mAcknowledgeInterruptEnable = false; mSlotNumber = false; mBaudrateReloadValue = 0;
		mSioMode = 0; mSioControl = 0; mSioInternal = 0; mSioBaudrateReloadValue = 0;
		mTransmitData = 0; mReceiveShift = 0; mTransmitPending = false; mTransmitEnableLatched = false;
		mTransferElapses = 0; mAckDelayCounter = 0; mAckAssertCounter = 0;
		mBaudrateTimer = BaudrateReload();
	}

	uint32 Receive()
	{
		uint32 data = (uint32)(mReceiveData & 0xff);
		mReceiveData >>= 8;
		if (mReceiveSize != 0) mReceiveSize--;
		return data;
	}

	void Transmit(uint32 data)
	{
		mTransmitData = data & 0xff;
		mTransmitPending = true;
		mTransmitEnableLatched = mTransmitEnable;
		mTransmitStarted = false;
		StartTransfer();
	}

	void Transfer(PeripheralDevice dev, uint32 data)
	{
		if (dev == null) { mReceiveShift = 0xff; return; }
		mReceiveShift = dev.Bus((uint8)data);
		uint32 clocks = dev.Acknowledge();
		if (clocks != 0) mAckDelayCounter = (int32)clocks;
	}

	void StartTransfer()
	{
		if (mTransferElapses != 0 || !mTransmitPending) return;
		if (!mTransmitEnable && !mTransmitEnableLatched) return;

		uint32 data = mTransmitData;
		mTransmitPending = false;
		mTransmitFinished = false;

		mTransferElapses = 2 * (5 + mCharacterLength + (mParityEnable ? 1U : 0U));

		int slot = mSlotNumber ? 1 : 0;
		let controller = mController[slot];
		let memoryCard = mMemoryCard[slot];
		mReceiveShift = 0xff;
		if (mJoyOutput)
		{
			if (memoryCard == null || !memoryCard.Active()) Transfer(controller, data);
			if (controller == null || !controller.Active()) Transfer(memoryCard, data);
		}
		mReceiveShift &= (1U << (int)(5 + mCharacterLength)) - 1;
		uint32 clocks = NextEvent();
		if (clocks != 0) mSys.mCpu.SetNextEvent(clocks);
	}

	void ResetDevices()
	{
		for (int i < 2)
		{
			if (mController[i] != null) mController[i].Reset();
			if (mMemoryCard[i] != null) mMemoryCard[i].Reset();
		}
	}

	public override uint32 ReadByte(uint32 address) => 0;

	public override uint32 ReadHalf(uint32 address)
	{
		uint32 data = 0;

		// JOY_RX_DATA
		if (address == 0x1f801040)
		{
			data = (uint32)(mReceiveData & 0xffff);
			Receive();
			return data;
		}

		// JOY_STAT
		if (address == 0x1f801044)
		{
			data |= mTransmitStarted ? 1U : 0;
			data |= mReceiveSize > 0 ? 2U : 0;
			data |= mTransmitFinished ? 4U : 0;
			data |= mParityError ? 8U : 0;
			data |= mAcknowledgeAsserted ? 0x80U : 0;
			data |= mInterruptRequest ? 0x200U : 0;
			data |= (mBaudrateTimer & 0x1f) << 11;
			return data;
		}

		if (address == 0x1f801046) return (mBaudrateTimer >> 5) & 0xffff;

		// JOY_MODE
		if (address == 0x1f801048)
		{
			data |= mBaudrateReloadFactor & 3;
			data |= (mCharacterLength & 3) << 2;
			data |= mParityEnable ? 0x10U : 0;
			data |= mParityType ? 0x20U : 0;
			data |= mClockOutputPolarity ? 0x100U : 0;
			return data;
		}

		// JOY_CTRL
		if (address == 0x1f80104a)
		{
			data |= mTransmitEnable ? 1U : 0;
			data |= mJoyOutput ? 2U : 0;
			data |= mReceiveEnable ? 4U : 0;
			data |= mUnknownCtrl3 ? 8U : 0;
			data |= mUnknownCtrl5 ? 0x20U : 0;
			data |= (mReceiveInterruptMode & 3) << 8;
			data |= mTransmitInterruptEnable ? 0x400U : 0;
			data |= mReceiveInterruptEnable ? 0x800U : 0;
			data |= mAcknowledgeInterruptEnable ? 0x1000U : 0;
			data |= mSlotNumber ? 0x2000U : 0;
			return data;
		}

		// JOY_BAUD
		if (address == 0x1f80104e) return mBaudrateReloadValue & 0xffff;

		if (address == 0x1f801042 || address == 0x1f80104c) return 0;
		if (address == 0x1f801050 || address == 0x1f801052 || address == 0x1f801054 || address == 0x1f801056) return 0;
		if (address == 0x1f801058) return mSioMode;
		if (address == 0x1f80105a) return mSioControl & 0x1faf;
		if (address == 0x1f80105c) return mSioInternal;
		if (address == 0x1f80105e) return mSioBaudrateReloadValue;

		return data;
	}

	public override uint32 ReadWord(uint32 address)
	{
		// JOY_RX_DATA
		if (address == 0x1f801040)
		{
			uint32 data = (uint32)mReceiveData;
			for (int b < 4) Receive();
			return data;
		}

		if (address >= 0x1f801044 && address <= 0x1f80105c)
			return ReadHalf(address) | (ReadHalf(address + 2) << 16);

		return 0;
	}

	public override void WriteByte(uint32 address, uint32 data) {}

	public override void WriteHalf(uint32 address, uint32 data)
	{
		// JOY_TX_DATA
		if (address == 0x1f801040) { Transmit(data); return; }

		// JOY_MODE
		if (address == 0x1f801048)
		{
			mBaudrateReloadFactor = data & 3;
			mCharacterLength = (data >> 2) & 3;
			mParityEnable = ((data >> 4) & 1) != 0;
			mParityType = ((data >> 5) & 1) != 0;
			mClockOutputPolarity = ((data >> 8) & 1) != 0;
			return;
		}

		// JOY_CTRL
		if (address == 0x1f80104a)
		{
			bool acknowledge = ((data >> 4) & 1) != 0;
			bool reset = ((data >> 6) & 1) != 0;
			mTransmitEnable = (data & 1) != 0;
			mJoyOutput = (data & 2) != 0;
			mReceiveEnable = (data & 4) != 0;
			mUnknownCtrl3 = (data & 8) != 0;
			mUnknownCtrl5 = (data & 0x20) != 0;
			mReceiveInterruptMode = (data >> 8) & 3;
			mTransmitInterruptEnable = ((data >> 10) & 1) != 0;
			mReceiveInterruptEnable = ((data >> 11) & 1) != 0;
			mAcknowledgeInterruptEnable = ((data >> 12) & 1) != 0;
			mSlotNumber = ((data >> 13) & 1) != 0;

			if (!mJoyOutput) ResetDevices();

			if (acknowledge || reset)
			{
				mParityError = false;
				mInterruptRequest = false;
				mSys.mInterrupt.Lower((uint32)Interrupt.Src.Peripheral);
			}

			if (reset)
			{
				mTransmitEnable = false; mJoyOutput = false; mReceiveEnable = false; mUnknownCtrl3 = false; mUnknownCtrl5 = false;
				mReceiveInterruptMode = 0; mTransmitInterruptEnable = false; mReceiveInterruptEnable = false;
				mAcknowledgeInterruptEnable = false; mSlotNumber = false;

				mBaudrateReloadFactor = 0; mCharacterLength = 0; mParityEnable = false; mParityType = false; mClockOutputPolarity = false;

				mBaudrateReloadValue = 0;
				mReceiveSize = 0;
				mTransmitPending = false;
				mTransmitEnableLatched = false;
				mTransmitStarted = true;
				mTransmitFinished = true;
				mTransferElapses = 0;
				mAckDelayCounter = 0;
				mAckAssertCounter = 0;
				mAcknowledgeAsserted = false;

				ResetDevices();
			}
			StartTransfer();
			PollInterrupt();
			return;
		}

		// JOY_BAUD
		if (address == 0x1f80104e)
		{
			mBaudrateReloadValue = data & 0xffff;
			mBaudrateTimer = BaudrateReload();
			return;
		}

		if (address == 0x1f801042 || address == 0x1f801044 || address == 0x1f801046 || address == 0x1f80104c) return;
		if (address == 0x1f801050 || address == 0x1f801052 || address == 0x1f801054 || address == 0x1f801056) return;
		if (address == 0x1f801058) { mSioMode = data & 0xff; return; }

		if (address == 0x1f80105a)
		{
			mSioControl = data & 0x1faf;
			if (((data >> 6) & 1) != 0)
			{
				mSioControl = 0;
				mSioMode = 0;
				mSioBaudrateReloadValue = 0;
			}
			return;
		}

		if (address == 0x1f80105c) { mSioInternal = data & 0xffff; return; }
		if (address == 0x1f80105e) { mSioBaudrateReloadValue = data & 0xffff; return; }
	}

	public override void WriteWord(uint32 address, uint32 data) { WriteHalf(address, data); }
}
