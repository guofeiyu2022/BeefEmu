// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
// Port of ares/sfc/system, ares/sfc/controller (gamepad) for the Super Famicom core.
using System;
using System.Collections;

namespace BeefEmu.SFC;

// ares/sfc/controller/gamepad
class SfcGamepad
{
	public bool up, down, left, right, b, a, y, x, l, r, select, start; // current host state
	bool mLatched;
	uint32 mCounter;
	bool mYHold, mUpLatch, mDownLatch, mXHold, mLeftLatch, mRightLatch;

	public uint32 Data()
	{
		if (mLatched) return b ? 1U : 0U;

		// note: D-pad physically prevents up+down and left+right from being pressed at the same time
		uint32 c = mCounter;
		mCounter = (mCounter + 1) & 0xff;
		switch (c)
		{
		case 0: return b ? 1U : 0U;
		case 1: return y ? 1U : 0U;
		case 2: return select ? 1U : 0U;
		case 3: return start ? 1U : 0U;
		case 4: return mUpLatch ? 1U : 0U;
		case 5: return mDownLatch ? 1U : 0U;
		case 6: return mLeftLatch ? 1U : 0U;
		case 7: return mRightLatch ? 1U : 0U;
		case 8: return a ? 1U : 0U;
		case 9: return x ? 1U : 0U;
		case 10: return l ? 1U : 0U;
		case 11: return r ? 1U : 0U;
		case 12, 13, 14, 15: return 0; // 4-bit device signature
		default: break;
		}

		mCounter = 16;
		return 1;
	}

	public void Latch(bool data)
	{
		if (mLatched == data) return;
		mLatched = data;
		mCounter = 0;

		if (!mLatched)
		{
			if (!(up && down))
			{
				mYHold = false; mUpLatch = up; mDownLatch = down;
			}
			else if (!mYHold)
			{
				mYHold = true;
				let t = mUpLatch; mUpLatch = mDownLatch; mDownLatch = t;
			}

			if (!(left && right))
			{
				mXHold = false; mLeftLatch = left; mRightLatch = right;
			}
			else if (!mXHold)
			{
				mXHold = true;
				let t = mLeftLatch; mLeftLatch = mRightLatch; mRightLatch = t;
			}
		}
	}
}

class SfcPort
{
	public SfcGamepad mDevice;

	public uint32 Data() => mDevice != null ? mDevice.Data() : 0;
	public void Latch(bool data) { if (mDevice != null) mDevice.Latch(data); }
}

class Sfc
{
	public Scheduler mSched = new .() ~ delete _;
	public Bus mBus;
	public Cpu mCpu;
	public Smp mSmp;
	public Dsp mDsp;
	public Ppu mPpu;
	public SfcCartridge mCart;
	public SfcPort mPort1 = new .() ~ delete _;
	public SfcPort mPort2 = new .() ~ delete _;

	public bool mPal;
	public double mCpuFrequency = 315.0 / 88.0 * 1000000.0 * 6.0; // Constants::Colorburst::NTSC * 6.0
	public double mApuFrequency = 32040.0 * 768.0;

	public this()
	{
		mSched.InitHost();
		mBus = new Bus(this);
		mCpu = new Cpu(this);
		mSmp = new Smp(this);
		mDsp = new Dsp(this);
		mPpu = new Ppu(this);
		mCart = new SfcCartridge(this);
		mPort1.mDevice = new SfcGamepad();
	}

	public ~this()
	{
		delete mPort1.mDevice;
		delete mCart;
		delete mPpu;
		delete mDsp;
		delete mSmp;
		delete mCpu;
		delete mBus;
	}

	public bool LoadRom(List<uint8> rom, String error)
	{
		if (!mCart.Load(rom, error)) return false;
		mPal = mCart.mPal;
		mCpuFrequency = !mPal ? 315.0 / 88.0 * 1000000.0 * 6.0 : 4433618.75 * 4.8;
		return true;
	}

	public void Power(bool reset)
	{
		if (!reset)
		{
			mSched.Reset();
			mBus.Reset();
			mCart.MapBoard();
		}
		mCpu.Power(reset);
		mSmp.Power(reset);
		mDsp.Power(reset);
		mPpu.Power(reset);
		mCart.Power(reset);
		mSched.Power(mCpu.mThread);
	}

	public void RunFrame()
	{
		mSched.Enter();
	}
}
