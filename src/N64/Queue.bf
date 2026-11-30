// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
// Port of ares nall/priority-queue.hpp (binary min-heap of timed events) as used by ares/n64 (struct Queue).
// `clock` units are CPU clocks (ares Thread::clock of the CPU, i.e. half-cycles at 187.5 MHz).
namespace BeefEmu.N64;

class Queue
{
	public const int Capacity = 512;

	struct Entry
	{
		public uint32 clock;
		public uint32 event;
		public bool valid;
	}

	uint32 mClock;
	uint32 mSize;
	Entry[Capacity] mHeap;

	public void Reset()
	{
		mClock = 0;
		mSize = 0;
	}

	// returns true if x is greater than or equal to y
	static bool Ge(uint32 x, uint32 y) => (uint32)(x - y) < 0x7fffffff;

	// priority_queue::step(): advance the clock; the caller then drains due events with Next().
	public void Advance(uint32 clocks)
	{
		mClock += clocks;
	}

	// Pops the next due event (skipping removed ones). The caller may Insert() while draining, like the
	// callback in ares may.
	public bool Next(out uint32 event)
	{
		while (mSize != 0 && Ge(mClock, mHeap[0].clock))
		{
			if (RemoveFirst(out event)) return true;
		}
		event = 0;
		return false;
	}

	public bool Insert(uint32 event, uint32 clock)
	{
		if (mSize >= Capacity) return false;

		uint32 child = mSize++;
		var clock;
		clock += mClock;

		while (child != 0)
		{
			uint32 parent = (child - 1) >> 1;
			if (Ge(clock, mHeap[parent].clock)) break;

			mHeap[child].clock = mHeap[parent].clock;
			mHeap[child].event = mHeap[parent].event;
			mHeap[child].valid = mHeap[parent].valid;
			child = parent;
		}

		mHeap[child].clock = clock;
		mHeap[child].event = event;
		mHeap[child].valid = true;
		return true;
	}

	bool RemoveFirst(out uint32 event)
	{
		event = mHeap[0].event;
		bool valid = mHeap[0].valid;

		uint32 parent = 0;
		mSize--;
		uint32 clock = mHeap[mSize].clock;

		while (true)
		{
			uint32 child = (parent << 1) + 1;
			if (child >= mSize) break;

			if (child + 1 < mSize && Ge(mHeap[child].clock, mHeap[child + 1].clock)) child++;
			if (Ge(mHeap[child].clock, clock)) break;

			mHeap[parent].clock = mHeap[child].clock;
			mHeap[parent].event = mHeap[child].event;
			mHeap[parent].valid = mHeap[child].valid;
			parent = child;
		}

		mHeap[parent].clock = clock;
		mHeap[parent].event = mHeap[mSize].event;
		mHeap[parent].valid = mHeap[mSize].valid;

		return valid;
	}

	// priority_queue::remove(event): invalidates every queued instance, returns the longest remaining time.
	public uint32 Remove(uint32 event)
	{
		uint32 cycles = 0;
		for (uint32 i = 0; i < mSize; i++)
		{
			if (mHeap[i].event == event)
			{
				mHeap[i].valid = false;
				uint32 left = mHeap[i].clock - mClock;
				if (left > cycles) cycles = left;
			}
		}
		return cycles;
	}

	public int32 TimeToNextEvent()
	{
		if (mSize == 0) return 0x7fff'ffff;
		return (int32)(mHeap[0].clock - mClock);
	}

	public uint32 Size => mSize;
	public uint32 Clock => mClock;
}
