// Development tool: a poor man's sampling profiler. A background thread suspends the emulation thread every
// millisecond, reads its instruction pointer and counts it; DbgHelp turns the hottest addresses into function names.
using System;
using System.Collections;
using System.Threading;

namespace BeefEmu.GBA;

static class SamplingProfiler
{
	[Import("kernel32.lib"), CLink, CallingConvention(.Stdcall)] static extern void* OpenThread(uint32 access, int32 inherit, uint32 threadId);
	[Import("kernel32.lib"), CLink, CallingConvention(.Stdcall)] static extern uint32 GetCurrentThreadId();
	[Import("kernel32.lib"), CLink, CallingConvention(.Stdcall)] static extern void* GetCurrentProcess();
	[Import("kernel32.lib"), CLink, CallingConvention(.Stdcall)] static extern uint32 SuspendThread(void* h);
	[Import("kernel32.lib"), CLink, CallingConvention(.Stdcall)] static extern uint32 ResumeThread(void* h);
	[Import("kernel32.lib"), CLink, CallingConvention(.Stdcall)] static extern int32 GetThreadContext(void* h, void* ctx);
	[Import("dbghelp.lib"), CLink, CallingConvention(.Stdcall)] static extern int32 SymInitialize(void* process, char8* path, int32 invade);
	[Import("dbghelp.lib"), CLink, CallingConvention(.Stdcall)] static extern int32 SymFromAddr(void* process, uint64 address, uint64* displacement, void* symbol);
	[Import("dbghelp.lib"), CLink, CallingConvention(.Stdcall)] static extern uint32 SymSetOptions(uint32 options);
	[Import("dbghelp.lib"), CLink, CallingConvention(.Stdcall)] static extern int32 SymGetLineFromAddr64(void* process, uint64 address, uint32* displacement, void* line);
	[Import("winmm.lib"), CLink, CallingConvention(.Stdcall)] static extern uint32 timeBeginPeriod(uint32 ms);

	static void* sTarget;
	static volatile bool sRun;
	static System.Threading.Thread sThread;
	static uint64[] sSamples; // allocated only while profiling (16 MB)
	static int sCount;

	public static void Start()
	{
		delete sSamples;
		sSamples = new uint64[2000000];
		sCount = 0;
		timeBeginPeriod(1);
		sTarget = OpenThread(0x1fffff, 0, GetCurrentThreadId());
		sRun = true;
		sThread = new System.Threading.Thread(new => SampleLoop);
		sThread.Start(false);
	}

	static void SampleLoop()
	{
		uint8[] raw = new uint8[1504];
		defer delete raw;
		uint8* ctx = (uint8*)(void*)(((int)(void*)raw.CArray() + 15) & ~15);
		while (sRun)
		{
			System.Threading.Thread.Sleep(1);
			SuspendThread(sTarget);
			*(uint32*)(ctx + 0x30) = 0x100001; // CONTEXT_CONTROL
			if (GetThreadContext(sTarget, ctx) != 0 && sCount < sSamples.Count)
				sSamples[sCount++] = *(uint64*)(ctx + 0xf8); // Rip
			ResumeThread(sTarget);
		}
	}

	public static void StopAndReport(int top = 40)
	{
		sRun = false;
		sThread.Join();
		delete sThread;

		SymSetOptions(0x2 /*UNDNAME*/ | 0x4 /*DEFERRED_LOADS*/ | 0x10 /*LOAD_LINES*/);
		void* proc = GetCurrentProcess();
		SymInitialize(proc, null, 1);

		// bucket by symbol (resolve each distinct address once)
		Dictionary<uint64, int> byAddr = scope .();
		for (int i < sCount) { if (byAddr.TryGetValue(sSamples[i], var cnt)) byAddr[sSamples[i]] = cnt + 1; else byAddr[sSamples[i]] = 1; }

		Dictionary<String, int> byName = scope .();
		List<String> owned = scope .();
		uint8[] symBuf = scope uint8[512];
		for (let kv in byAddr)
		{
			uint8* sym = (uint8*)(void*)(((int)(void*)symBuf.CArray() + 7) & ~7);
			*(uint32*)(sym + 0) = 88;      // SizeOfStruct
			*(uint32*)(sym + 80) = 380;    // MaxNameLen
			uint64 disp = 0;
			String name = scope:: String();
			if (SymFromAddr(proc, kv.key, &disp, sym) != 0)
				name.Append((char8*)(sym + 84));
			else
				name.AppendF("0x{:X}", kv.key);
			if (byName.TryGetValue(name, var cnt)) byName[name] = cnt + kv.value;
			else { owned.Add(name); byName[name] = kv.value; }
		}

		var list = scope List<(String name, int count)>();
		for (let kv in byName) list.Add((kv.key, kv.value));
		list.Sort(scope (a, b) => b.count <=> a.count);

		Console.WriteLine($"samples: {sCount}");
		for (int i < Math.Min(top, list.Count))
			Console.WriteLine($"  {(double)list[i].count * 100.0 / sCount,5:F1} %  {list[i].name}");
		// by source line
		Dictionary<String, int> byLine = scope .();
		uint8[] lineBuf = scope uint8[64];
		for (let kv in byAddr)
		{
			uint8* ln = (uint8*)(void*)(((int)(void*)lineBuf.CArray() + 7) & ~7);
			*(uint32*)(ln + 0) = 40;
			uint32 d = 0;
			String key = scope:: String();
			if (SymGetLineFromAddr64(proc, kv.key, &d, ln) != 0)
			{
		
		String file = scope .((char8*)*(void**)(ln + 24));
		
		key.AppendF("{}:{}", System.IO.Path.GetFileName(file, .. scope .()), *(uint32*)(ln + 16));
			}
			else key.AppendF("0x{:X}", kv.key);
			if (byLine.TryGetValue(key, var c2)) byLine[key] = c2 + kv.value; else byLine[key] = kv.value;
		}
		var lines = scope List<(String name, int count)>();
		for (let kv in byLine) lines.Add((kv.key, kv.value));
		lines.Sort(scope (a, b) => b.count <=> a.count);
		Console.WriteLine("by line:");
		for (int i < Math.Min(40, lines.Count))
			Console.WriteLine($"  {(double)lines[i].count * 100.0 / sCount,5:F1} %  {lines[i].name}");

		DeleteAndNullify!(sSamples);
	}
}
