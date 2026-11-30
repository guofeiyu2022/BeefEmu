// Ported from ares (ISC license), ares/fc/controller/gamepad/gamepad.cpp
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
using System;

namespace BeefEmu.FC;

class Gamepad
{
	// Live button state, written by the frontend.
	public bool mUp, mDown, mLeft, mRight, mB, mA, mSelect, mStart;

	bool mLatched;
	uint32 mCounter;

	bool mYHold, mUpLatch, mDownLatch;
	bool mXHold, mLeftLatch, mRightLatch;

	// n3: bit0 = serial data, bit1/bit2 unused on a standard pad
	public uint8 Data()
	{
		if (mLatched)
			return mA ? 1 : 0;

		uint32 c = mCounter;
		mCounter++;
		switch (c)
		{
		case 0: return mA ? 1 : 0;
		case 1: return mB ? 1 : 0;
		case 2: return mSelect ? 1 : 0;
		case 3: return mStart ? 1 : 0;
		case 4: return mUpLatch ? 1 : 0;
		case 5: return mDownLatch ? 1 : 0;
		case 6: return mLeftLatch ? 1 : 0;
		case 7: return mRightLatch ? 1 : 0;
		}

		mCounter = 8;
		return 1;
	}

	public void Latch(bool data)
	{
		if (mLatched == data) return;
		mLatched = data;
		mCounter = 0;

		if (!mLatched)
		{
			// Opposing directions: report the first one pressed, never both (ares behaviour).
			if (!(mUp & mDown))
			{
				mYHold = false;
				mUpLatch = mUp;
				mDownLatch = mDown;
			}
			else if (!mYHold)
			{
				mYHold = true;
				let t = mUpLatch;
				mUpLatch = mDownLatch;
				mDownLatch = t;
			}

			if (!(mLeft & mRight))
			{
				mXHold = false;
				mLeftLatch = mLeft;
				mRightLatch = mRight;
			}
			else if (!mXHold)
			{
				mXHold = true;
				let t = mLeftLatch;
				mLeftLatch = mRightLatch;
				mRightLatch = t;
			}
		}
	}
}
