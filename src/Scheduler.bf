// Ported from ares (ISC license), ares/ares/scheduler/{thread,scheduler}.*
// Copyright (c) 2004-2025 ares team, Near et al. See ../LICENSE-ares.txt
//
// ares runs CPU, PPU, APU, Display, Player and the cartridge RTC as libco coroutines. The GBA core
// depends on that heavily (nested synchronize() calls, threads suspended mid-step), so instead of
// restructuring every main() into a state machine this port uses Win32 fibers, which behave like
// libco: SwitchToFiber == co_switch, each fiber has its own stack, and a fiber keeps its place
// until somebody switches back to it.
//
// Rules inherited from the measurements in tools/ (see NOTES): fiber code must not allocate on the
// heap (the Beef Debug runtime's allocator bookkeeping breaks on foreign stacks); everything the
// emulated threads touch is allocated up front on the host fiber.
using System;
using System.Collections;

namespace BeefEmu;

interface IThreadMain
{
	void Main();
}

static class Fiber
{
	public typealias FiberProc = function [CallingConvention(.Stdcall)] void(void* param);

	[Import("kernel32.lib"), CLink, CallingConvention(.Stdcall)] public static extern void* ConvertThreadToFiber(void* param);
	[Import("kernel32.lib"), CLink, CallingConvention(.Stdcall)] public static extern int32 ConvertFiberToThread();
	[Import("kernel32.lib"), CLink, CallingConvention(.Stdcall)] public static extern void* CreateFiber(uint stackSize, FiberProc proc, void* param);
	[Import("kernel32.lib"), CLink, CallingConvention(.Stdcall)] public static extern void SwitchToFiber(void* fiber);
	[Import("kernel32.lib"), CLink, CallingConvention(.Stdcall)] public static extern void DeleteFiber(void* fiber);
	[Import("kernel32.lib"), CLink, CallingConvention(.Stdcall)] public static extern void GetCurrentThreadStackLimits(out uint low, out uint high);
}

// The Beef Debug runtime's leak-detecting GC scans every thread's stack from the suspended thread's stack pointer up to
// the stack base in the TEB. While the host thread is inside a fiber, SwitchToFiber has swapped the TEB stack range to
// the fiber's stack, so the host's own stack (Main's args, scope-allocated games and everything only they reference)
// is never scanned and those objects are reported as leaks on exit. This root callback scans the parked host stack.
static class HostStackRoot
{
	static volatile uint sParkedSp; // stack pointer of the host while it is switched away to a fiber, 0 otherwise
	static uint sStackHigh;
	static bool sRegistered;

	public static void Park(void* sp)
	{
#if BF_ENABLE_REALTIME_LEAK_CHECK
		if (!sRegistered)
		{
			sRegistered = true;
			// the GC owns the delegate: its root-callback Event deletes it when the GC shuts down
			GC.AddRootCallback(new => MarkHostStack);
		}
		Fiber.GetCurrentThreadStackLimits(var low, out sStackHigh);
		sParkedSp = (uint)(int)sp;
#endif
	}

	public static void Unpark() { sParkedSp = 0; }

	// Runs on the GC thread while the other threads are suspended: must not allocate.
	static Result<void> MarkHostStack()
	{
		uint sp = sParkedSp;
		if ((sp != 0) && (sp < sStackHigh))
			GC.Mark((void*)(int)sp, (int)(sStackHigh - sp));
		return .Ok;
	}
}

class Thread
{
	public const uint64 Second = 0x7fff'ffff'ffff'ffffUL;
	const uint StackSize = 1024 * 1024; // ares uses 128 KiB; Beef frames are larger

	public Scheduler mSched;
	public IThreadMain mOwner;
	public void* mFiber;
	public uint32 mUniqueID;
	public uint64 mFrequency;
	public uint64 mScalar;
	public uint64 mClock;

	public this(Scheduler sched, IThreadMain owner)
	{
		mSched = sched;
		mOwner = owner;
	}

	public ~this()
	{
		Destroy();
	}

	[CallingConvention(.Stdcall)]
	static void Enter(void* param)
	{
		let thread = (Thread)Internal.UnsafeCastToObject(param);
		while (true)
		{
			thread.mSched.SynchronizeMarker();
			thread.mOwner.Main();
		}
	}

	public bool Active => mSched.Active == mFiber;

	public void SetFrequency(double frequency)
	{
		mFrequency = (uint64)(frequency + 0.5);
		mScalar = Second / mFrequency;
	}

	// Thread::create(): (re)start the coroutine from its entry point. Must be called from the host
	// fiber, never from inside the fiber that is being replaced.
	public void Create(double frequency)
	{
		if (mFiber != null) Fiber.DeleteFiber(mFiber);
		mFiber = Fiber.CreateFiber(StackSize, => Enter, Internal.UnsafeCastToPtr(this));
		SetFrequency(frequency);
		mClock = 0;
		mSched.Append(this);
	}

	public void Destroy()
	{
		mSched.Remove(this);
		if (mFiber != null) Fiber.DeleteFiber(mFiber);
		mFiber = null;
	}

	[Inline] public void Step(uint32 clocks)
	{
		mClock += mScalar * clocks;
	}

	// Ensure all threads are caught up to this one before proceeding.
	public void Synchronize()
	{
		for (let thread in mSched.mThreads)
			Synchronize(thread);
	}

	// Ensure the specified thread is caught up to this one before proceeding.
	public void Synchronize(Thread thread)
	{
		while (thread.mClock < mClock && thread.mFiber != null)
		{
			if (mSched.Synchronizing) break;
			mSched.SwitchTo(thread);
		}
	}

	public void Synchronize(Thread a, Thread b)
	{
		Synchronize(a);
		Synchronize(b);
	}
}

class Scheduler
{
	public List<Thread> mThreads = new .() ~ delete _;
	void* mHost;
	void* mResume;
	void* mPrimary;
	void* mActive;
	static void* sHostFiber;
	static bool sHostConverted; // the main thread is turned into a fiber once per process
	bool mHostConverted;
	public bool mFrameDone;

	// optional profiling: wall time per thread (by uniqueID, 15 = host) and number of fiber switches
	public bool mProfile;
	public int64[16] mProfTicks;
	public int64 mProfSwitches;
	int64 mProfLast;
	int mProfCurrent = 15;

	void ProfSwitch(int next)
	{
		int64 now = System.Diagnostics.Stopwatch.GetTimestamp();
		mProfTicks[mProfCurrent] += now - mProfLast;
		mProfLast = now;
		mProfCurrent = next;
		mProfSwitches++;
	}

	public void* Active => mActive;
	public bool Synchronizing => false; // save-state synchronize modes are not ported

	public ~this()
	{
		// the host fiber stays converted for the lifetime of the process
	}

	// Becomes a fiber itself so it can be switched away from and back to.
	public void InitHost()
	{
		if (!sHostConverted)
		{
			sHostFiber = Fiber.ConvertThreadToFiber(null);
			sHostConverted = true;
		}
		mHost = sHostFiber;
		mActive = mHost;
		mHostConverted = true;
	}

	public void Reset() { mThreads.Clear(); }

	public void SwitchTo(Thread thread)
	{
		if (mProfile) ProfSwitch((int)thread.mUniqueID);
		mActive = thread.mFiber;
		Fiber.SwitchToFiber(thread.mFiber);
	}

	// if threads A and B both have a clock value of 0, it is ambiguous which should run first.
	// to resolve this, a uniqueID is assigned to each thread when appended to the scheduler.
	// the first unused ID is selected, to avoid the uniqueID growing in an unbounded fashion.
	uint32 UniqueID()
	{
		uint32 id = 0;
		while (true)
		{
			bool used = false;
			for (let t in mThreads) if (t.mUniqueID == id) { used = true; break; }
			if (!used) return id;
			id++;
		}
	}

	// find the clock time of the furthest behind thread.
	uint64 Minimum()
	{
		uint64 minimum = uint64.MaxValue;
		for (let t in mThreads)
			minimum = Math.Min(minimum, t.mClock - t.mUniqueID);
		return minimum;
	}

	// find the clock time of the furthest ahead thread.
	uint64 Maximum()
	{
		uint64 maximum = 0;
		for (let t in mThreads)
			maximum = Math.Max(maximum, t.mClock - t.mUniqueID);
		return maximum;
	}

	public bool Append(Thread thread)
	{
		if (mThreads.Contains(thread)) return false;
		thread.mUniqueID = UniqueID();
		thread.mClock = Maximum() + thread.mUniqueID;
		mThreads.Add(thread);
		return true;
	}

	public void Remove(Thread thread)
	{
		mThreads.Remove(thread);
	}

	// power cycle and soft reset events: assigns the primary thread and resets all thread clocks.
	public void Power(Thread primary)
	{
		mPrimary = primary.mFiber;
		mResume = primary.mFiber;
		for (let t in mThreads)
			t.mClock = t.mUniqueID;
	}

	// System::run(): run until the PPU reports a finished frame.
	public void Enter()
	{
		mFrameDone = false;
		mHost = mActive;
		mActive = mResume;
		if (mProfile) { mProfLast = System.Diagnostics.Stopwatch.GetTimestamp(); ProfSwitch(ResumeId()); }
		int marker = 0;
		HostStackRoot.Park(&marker);
		Fiber.SwitchToFiber(mResume);
		HostStackRoot.Unpark();
	}

	public void Exit()
	{
		// subtract the minimum time from all threads to prevent clock overflow.
		uint64 reduce = Minimum();
		for (let t in mThreads)
			t.mClock -= reduce;

		// return to the thread that entered the scheduler originally.
		mFrameDone = true;
		mResume = mActive;
		mActive = mHost;
		if (mProfile) ProfSwitch(15);
		Fiber.SwitchToFiber(mHost);
	}

	// marks a safe point (typically the beginning of the entry point) of a thread. Only used by
	// ares' save-state synchronization, which this port does not implement.
	public void SynchronizeMarker() {}

	int ResumeId()
	{
		for (let t in mThreads) if (t.mFiber == mResume) return (int)t.mUniqueID;
		return 15;
	}
}
