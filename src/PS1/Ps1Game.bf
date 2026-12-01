using System;
using SDL3;
using System.IO;
using System.Collections;

namespace BeefEmu.PS1;

// Headless helpers for the PlayStation core (the window frontend integration comes with the GPU port).
static class Ps1Tools
{

	// biosPath: --bios, or null to search like the window frontend (next to PS1_DISC, the executable, the Roms folder)
	public static int RunTest(StringView? biosPath, int frames)
	{
		let ps1 = new Ps1();
		defer delete ps1;
		// the disc is inserted first: its region decides which BIOS image is searched for
		String discPath = scope .();
		bool hasDisc = Environment.GetEnvironmentVariable("PS1_DISC", discPath) case .Ok;
		if (hasDisc)
		{
			String derr = scope .();
			if (!ps1.mDisc.Insert(discPath, derr))
			{
				Console.WriteLine($"disc error: {derr}");
				return 1;
			}
			Console.WriteLine($"disc: region={ps1.mDisc.[Friend]Region} audio={ps1.mDisc.AudioCD}");
		}
		else
			discPath.Clear();

		String biosFile = scope .();
		if (biosPath != null)
			biosFile.Set(biosPath.Value);
		else
		{
			String region = scope .();
			if (hasDisc) Ps1Game.NormalizeRegion(ps1.mDisc.Region, region);
			if (!Ps1Game.FindBios("", discPath, region, biosFile))
			{
				Console.WriteLine("PlayStation BIOS not found: pass --bios <file>");
				return 1;
			}
		}
		Console.WriteLine($"bios: {biosFile}");
		var bios = scope List<uint8>();
		if (File.ReadAll(biosFile, bios) case .Err)
		{
			Console.WriteLine($"cannot read BIOS {biosFile}");
			return 1;
		}
		String error = scope .();
		if (!ps1.LoadBios(Span<uint8>(bios.Ptr, bios.Count), error))
		{
			Console.WriteLine($"BIOS error: {error}");
			return 1;
		}
		ps1.Power(false);

		int tapPeriod = 0, shotEvery = 0;
		String shotDir = scope .(".");
		{ String d = scope .(); if (Environment.GetEnvironmentVariable("PS1_SHOTDIR", d) case .Ok) shotDir.Set(d); }
		String tmp = scope .();
		if (Environment.GetEnvironmentVariable("PS1_TAP", tmp) case .Ok) tapPeriod = int.Parse(tmp).GetValueOrDefault();
		tmp.Clear();
		if (Environment.GetEnvironmentVariable("PS1_SHOTEVERY", tmp) case .Ok) shotEvery = int.Parse(tmp).GetValueOrDefault();
		var sw = scope System.Diagnostics.Stopwatch();
		sw.Start();
		for (int f = 0; f < frames; f++)
		{
			if (tapPeriod > 0 && f >= 600) { if (let pad = ps1.mPeripheral.mController[0] as DigitalGamepad) pad.cross = (f % tapPeriod) < 4; }
			ps1.RunFrame();
			if (shotEvery > 0 && f % shotEvery == 0) Ps1Shot.Save(ps1, scope $"{shotDir}/f{f}.png");
			if (f % 20 == 0 || f == frames - 1)
				Console.WriteLine($"frame {f}: pc={ps1.mCpu.pc:X8} status.im={ps1.mCpu.mInterruptMask:X2} istat={ps1.mInterrupt.ReadWord(0x1f801070):X} imask={ps1.mInterrupt.ReadWord(0x1f801074):X}");
		}
		sw.Stop();
		double secs = sw.ElapsedMilliseconds / 1000.0;
		Console.WriteLine($"time {secs:F2}s = {frames / Math.Max(secs, 0.001):F1} fps");
		String shot = scope .();
		if (Environment.GetEnvironmentVariable("PS1_SHOT", shot) case .Ok) Ps1Shot.Save(ps1, shot);
		Console.Out.Flush();
		return 0;
	}
}

static class Ps1Shot
{
	public static void Save(Ps1 ps1, StringView path)
	{
		let gpu = ps1.mGpu;
		SDL_Surface* surf = SDL.SDL_CreateSurfaceFrom((int32)gpu.mFrameWidth, (int32)gpu.mFrameHeight, .SDL_PIXELFORMAT_ARGB8888, &gpu.mFrame[0], (int32)gpu.mFrameWidth * 4);
		SDL.SDL_SavePNG(surf, scope String(path));
		SDL.SDL_DestroySurface(surf);
	}
}

// The currently loaded PlayStation disc: owns the Ps1 and writes the memory card when it is replaced or closed.
// The picture is stretched to a fixed 640x480 (4:3) frame because the console changes resolution at run time.
class Ps1Game : IGame
{
	public Ps1 mPs1;
	public String mRomPath = new .() ~ delete _;
	String mCardPath = new .() ~ delete _;
	public String mBiosPath = new .() ~ delete _;
	public bool mSaveEnabled = true;
	uint32[] mOut = new uint32[640 * 480] ~ delete _;

	public ~this() { Close(); }

	public StringView Name => "PlayStation";
	public StringView RomPath => mRomPath;
	public bool Loaded => mPs1 != null;
	public int32 Width => 640;
	public int32 Height => 480;
	public int32 DefaultScale => 1;
	public int32 AudioChannels => 2;
	public int32 AudioRate => 44100;
	public double FrameMs => (mPs1 != null && mPs1.mPal) ? 1000.0 / 50.0 : 1000.0 / 59.94;
	public uint32* Pixels => &mOut[0];

	public bool Accepts(StringView path) => path.EndsWith(".cue", .OrdinalIgnoreCase);

	void SaveCard()
	{
		if (mPs1 == null || !mSaveEnabled) return;
		if (let card = mPs1.mPeripheral.mMemoryCard[0] as MemoryCard) card.Save(mCardPath);
	}

	public void Close()
	{
		if (mPs1 == null) return;
		SaveCard();
		delete mPs1;
		mPs1 = null;
	}

	// disc region string -> "NTSC-J" / "NTSC-U" / "PAL", or empty when unknown (FindBios then prefers America)
	public static void NormalizeRegion(StringView discRegion, String result)
	{
		result.Set(discRegion);
		if (result.Contains("NTSC-J")) result.Set("NTSC-J");
		else if (result.Contains("NTSC-U") && result.Contains("PAL")) result.Clear();
		else if (result.Contains("NTSC-U")) result.Set("NTSC-U");
		else if (result.Contains("PAL")) result.Set("PAL");
	}

	// looks for a BIOS image next to the disc, in its parent folder, next to the executable or in the Roms folder
	public static bool FindBios(StringView explicitPath, StringView cuePath, StringView region, String result)
	{
		if (explicitPath.Length > 0 && File.Exists(explicitPath)) { result.Set(explicitPath); return true; }
		// default: scph5500 (Japan) / 5501 (America) / 5502 (Europe) by disc region, then older models of the same region
		String[7] names;
		if (region == "NTSC-J") names = .("scph5500.bin", "scph1000.bin", "scph3000.bin", "scph5501.bin", "scph1001.bin", "scph5502.bin", "scph1002.bin");
		else if (region == "PAL") names = .("scph5502.bin", "scph1002.bin", "scph7002.bin", "scph5501.bin", "scph1001.bin", "scph5500.bin", "scph1000.bin");
		else names = .("scph5501.bin", "scph1001.bin", "scph7001.bin", "scph5502.bin", "scph1002.bin", "scph5500.bin", "scph1000.bin");
		var dirs = scope List<String>();
		defer { for (let d in dirs) delete d; }
		if (cuePath.Length > 0)
		{
			var cueDir = new String();
			Path.GetDirectoryPath(cuePath, cueDir);
			dirs.Add(cueDir);
			var parent = new String();
			Path.GetDirectoryPath(cueDir, parent);
			dirs.Add(parent);
		}
		var exeDir = new String();
		var exe = scope String();
		Environment.GetExecutableFilePath(exe);
		Path.GetDirectoryPath(exe, exeDir);
		dirs.Add(exeDir);
		var exeBios = new String();
		Path.InternalCombine(exeBios, exeDir, "bios");
		dirs.Add(exeBios);
		dirs.Add(new String("C:/fyguo/Roms"));
		dirs.Add(new String("D:/fyguo/Roms"));
		for (let d in dirs)
		{
			for (let n in names)
			{
				var full = scope String();
				Path.InternalCombine(full, d, n);
				if (File.Exists(full)) { result.Set(full); return true; }
			}
		}
		return false;
	}

	public bool Load(StringView path, String error)
	{
		let ps1 = new Ps1();
		// the disc is read first: its region decides which BIOS image is used
		if (!ps1.mDisc.Insert(path, error))
		{
			delete ps1;
			return false;
		}
		String region = scope .();
		NormalizeRegion(ps1.mDisc.Region, region);
		String biosFile = scope .();
		if (!FindBios(mBiosPath, path, region, biosFile))
		{
			delete ps1;
			error.Append("PlayStation BIOS (scph5500/5501/5502.bin etc.) not found: put it next to the disc, the executable (or its bios folder), in C:/fyguo/Roms or D:/fyguo/Roms, or pass --bios");
			return false;
		}
		var bios = scope List<uint8>();
		if (File.ReadAll(biosFile, bios) case .Err)
		{
			delete ps1;
			error.AppendF("cannot read {}", biosFile);
			return false;
		}
		if (!ps1.LoadBios(Span<uint8>(bios.Ptr, bios.Count), error))
		{
			delete ps1;
			return false;
		}
		// BIOS region from the file name (SCPH-1000/3000/3500/5500 = Japan, x2 = Europe)
		String lower = scope String();
		Path.GetFileName(biosFile, lower);
		lower.ToLower();
		lower.Replace("-", ""); // "SCPH-5502.bin" and "scph_5502.bin" name the same model
		lower.Replace("_", "");
		ps1.mNtscJ = lower.StartsWith("scph1000") || lower.StartsWith("scph3000") || lower.StartsWith("scph3500") || lower.StartsWith("scph5500");
		ps1.mPal = lower.StartsWith("scph1002") || lower.StartsWith("scph5502") || lower.StartsWith("scph7002") || lower.StartsWith("scph7502") || lower.StartsWith("scph9002");

		// write the running game's card first: when the same disc is reopened the new instance must see its saves
		SaveCard();
		String card = scope .();
		Path.ChangeExtension(path, ".mcd", card);
		if (let mc = ps1.mPeripheral.mMemoryCard[0] as MemoryCard) mc.Load(card);
		ps1.Power(false);

		Close(); // saves the previous game first
		mPs1 = ps1;
		mRomPath.Set(path);
		mCardPath.Set(card);
		return true;
	}

	public void Reset() { if (mPs1 != null) mPs1.Power(true); }

	public void SetPad(PadState p)
	{
		let k = mPs1.mPeripheral.mController[0] as DigitalGamepad;
		if (k == null) return;
		k.up = p.up; k.down = p.down; k.left = p.left; k.right = p.right;
		k.cross = p.b; k.circle = p.a; k.square = p.y; k.triangle = p.x;
		k.l1 = p.l; k.r1 = p.r; k.l2 = p.l2; k.r2 = p.r2;
		k.select = p.select; k.start = p.start;
	}

	public void RunFrame()
	{
		mPs1.RunFrame();

		let gpu = mPs1.mGpu;
		int w = Math.Max(1, gpu.mFrameWidth), h = Math.Max(1, gpu.mFrameHeight);
		for (int y < 480)
		{
			let sy = y * h / 480;
			for (int x < 640)
				mOut[y * 640 + x] = gpu.mFrame[sy * w + x * w / 640];
		}
	}

	public int32 DrainAudio(float* buffer, int32 capacity)
	{
		return (int32)mPs1.mSpu.Drain(buffer, capacity);
	}
}

