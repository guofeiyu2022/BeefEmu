using System;
using System.IO;
using System.Collections;
using SDL3;

namespace BeefEmu.GB;

// The currently loaded Game Boy / Game Boy Color game: owns the Gb and writes battery saves when it is replaced or closed.
class GbGame : IGame
{
	// MBC7 tilt: the cart sees Center - (axis >> 8). While a tilt key (pad.cUp/cDown/cLeft/cRight) is held the
	// axis ramps toward +-kTiltMax by kTiltRise per frame and returns to 0 by kTiltFall per frame on release.
	// kTiltMax >> 8 = 112 sensor counts (about 1 g on real hardware), reached after 14 frames.
	public const int kTiltMax = 112 << 8;
	public const int kTiltRise = 8 << 8;
	public const int kTiltFall = 16 << 8;

	public Gb mGb;
	public String mRomPath = new .() ~ delete _;
	String mSavePath = new .() ~ delete _;
	String mRtcPath = new .() ~ delete _;
	public bool mSaveEnabled = true;
	float[] mDrain = new float[8192] ~ delete _;
	int mTiltX, mTiltY;
	bool mTiltUp, mTiltDown, mTiltLeft, mTiltRight;

	public ~this() { Close(); }

	public StringView Name => "Game Boy / Game Boy Color";
	public StringView RomPath => mRomPath;
	public bool Loaded => mGb != null;
	public int32 Width => 160;
	public int32 Height => 144;
	public int32 DefaultScale => 4;
	public int32 AudioChannels => 2;
	public int32 AudioRate => (int32)GbApu.kOutRate;
	public double FrameMs => 1000.0 / 59.7275;
	public uint32* Pixels => &mGb.mPpu.mFrame[0];

	public bool Accepts(StringView path) => path.EndsWith(".gb", .OrdinalIgnoreCase) || path.EndsWith(".gbc", .OrdinalIgnoreCase);

	public void Close()
	{
		if (mGb == null) return;
		if (mSaveEnabled) mGb.mCart.SaveFiles(mSavePath, mRtcPath);
		delete mGb;
		mGb = null;
	}

	public bool Load(StringView path, String error)
	{
		var rom = scope List<uint8>();
		if (File.ReadAll(path, rom) case .Err)
		{
			error.AppendF("cannot read {}", path);
			return false;
		}

		let gb = new Gb();
		if (!gb.LoadRom(rom, error))
		{
			delete gb;
			return false;
		}

		String sav = scope .();
		String rtc = scope .();
		Path.ChangeExtension(path, ".sav", sav);
		Path.ChangeExtension(path, ".rtc", rtc);
		gb.mCart.LoadSave(sav);
		gb.mCart.LoadRtc(rtc);
		gb.Power();

		Close(); // saves the previous game first
		mGb = gb;
		mRomPath.Set(path);
		mSavePath.Set(sav);
		mRtcPath.Set(rtc);
		mTiltX = 0; mTiltY = 0;
		return true;
	}

	public void Reset() { if (mGb != null) mGb.Power(); }

	public void SetPad(PadState p)
	{
		let k = mGb.mControls;
		k.up = p.up;
		k.down = p.down;
		k.left = p.left;
		k.right = p.right;
		k.b = p.b;
		k.a = p.a;
		k.select = p.select;
		k.start = p.start;
		// tilt carts (MBC7) are played by tilting: the arrow keys tilt as well as press the D-pad (menus need it)
		bool arrows = mGb.mCart.mBoard is GbBoardMBC7;
		mTiltUp = p.cUp || (arrows && p.up);
		mTiltDown = p.cDown || (arrows && p.down);
		mTiltLeft = p.cLeft || (arrows && p.left);
		mTiltRight = p.cRight || (arrows && p.right);
	}

	static int Ramp(int value, bool neg, bool pos)
	{
		var value;
		int target = 0;
		if (pos && !neg) target = kTiltMax;
		else if (neg && !pos) target = -kTiltMax;
		int step = target == 0 ? kTiltFall : kTiltRise;
		if (value < target) value = Math.Min(target, value + step);
		else if (value > target) value = Math.Max(target, value - step);
		return value;
	}

	public void RunFrame()
	{
		// right = +x, down = +y (ares axis convention; the cart reports Center - axis)
		mTiltX = Ramp(mTiltX, mTiltLeft, mTiltRight);
		mTiltY = Ramp(mTiltY, mTiltUp, mTiltDown);
		mGb.mCart.mAxisX = mTiltX;
		mGb.mCart.mAxisY = mTiltY;
		mGb.RunFrame();
	}

	public int32 DrainAudio(float* buffer, int32 capacity)
	{
		int32 total = 0;
		while (total < capacity)
		{
			int32 want = Math.Min(capacity - total, 8192);
			int n = mGb.mApu.Drain(mDrain.CArray(), want);
			if (n == 0) break;
			for (int i < n) buffer[total + i] = mDrain[i];
			total += (int32)n;
			if (n < want) break;
		}
		return total;
	}
}

struct GbPress
{
	public int button; // 0 up 1 down 2 left 3 right 4 a 5 b 6 start 7 select 8 cUp 9 cDown 10 cLeft 11 cRight
	public int from, to;
}

struct GbShotAt
{
	public int frame;
	public String path;
}

class GbTestOptions
{
	public int32 frames;
	public String shotPath;
	public List<GbPress> presses = new .() ~ delete _;
	public List<GbShotAt> shots = new .() ~ { for (let s in _) delete s.path; delete _; };

	static bool ButtonIndex(StringView name, out int idx)
	{
		String[?] names = .("up", "down", "left", "right", "a", "b", "start", "select", "cup", "cdown", "cleft", "cright");
		for (int i < names.Count)
			if (name.Equals(names[i], true)) { idx = i; return true; }
		idx = -1;
		return false;
	}

	// "start:300-310" or "a:500" (one frame)
	public bool AddPress(StringView spec)
	{
		int colon = spec.IndexOf(':');
		if (colon < 0) return false;
		GbPress p = default;
		if (!ButtonIndex(spec.Substring(0, colon), out p.button)) return false;
		var range = spec.Substring(colon + 1);
		int dash = range.IndexOf('-');
		if (dash < 0)
		{
			if (!(int.Parse(range) case .Ok(let a))) return false;
			p.from = a; p.to = a;
		}
		else
		{
			if (!(int.Parse(range.Substring(0, dash)) case .Ok(let a))) return false;
			if (!(int.Parse(range.Substring(dash + 1)) case .Ok(let b))) return false;
			p.from = a; p.to = b;
		}
		presses.Add(p);
		return true;
	}

	// "1200:out.png"
	public bool AddShot(StringView spec)
	{
		int colon = spec.IndexOf(':');
		if (colon < 0) return false;
		if (!(int.Parse(spec.Substring(0, colon)) case .Ok(let f))) return false;
		GbShotAt s;
		s.frame = f;
		s.path = new String(spec.Substring(colon + 1));
		shots.Add(s);
		return true;
	}
}

// Headless run
static class GbTools
{
	public static void SaveShot(Gb gb, StringView path)
	{
		SDL_Surface* surf = SDL.SDL_CreateSurfaceFrom(160, 144, .SDL_PIXELFORMAT_ARGB8888, &gb.mPpu.mFrame[0], 160 * 4);
		SDL.SDL_SavePNG(surf, scope String(path));
		SDL.SDL_DestroySurface(surf);
	}

	static void Describe(Gb gb, int frame, String outText)
	{
		uint32 hash = 2166136261;
		var colors = scope HashSet<uint32>();
		for (let px in gb.mPpu.mFrame)
		{
			hash = (hash ^ px) * 16777619;
			colors.Add(px);
		}
		outText.AppendF("frame {}: hash={:X8} colors={} pc={:X4} ly={} lcdc={}", frame, hash, colors.Count, gb.mCpu.mPc, gb.mPpu.mStatus.ly, gb.mPpu.mStatus.displayEnable ? 1 : 0);
	}

	public static int RunTest(StringView romPath, GbTestOptions o)
	{
		let game = scope GbGame();
		game.mSaveEnabled = false; // headless runs never touch .sav / .rtc files
		String error = scope .();
		if (!game.Load(romPath, error))
		{
			Console.WriteLine($"load failed: {error}");
			return 1;
		}
		let gb = game.mGb;
		let info = gb.mCart.mInfo;
		Console.WriteLine($"GB: mode={(gb.mCgb ? "CGB" : "DMG")} board={info.mapperName} label=\"{info.label}\" ram={info.ramSize} battery={info.battery} rtc={info.rtc} eeprom={info.eepromSize}");

		double sumSq = 0; float peak = 0; int64 audioCount = 0;
		var sw = scope System.Diagnostics.Stopwatch();
		sw.Start();
		for (int32 f = 0; f < o.frames; f++)
		{
			PadState pad = default;
			for (let p in o.presses)
			{
				if (f < p.from || f > p.to) continue;
				switch (p.button)
				{
				case 0: pad.up = true;
				case 1: pad.down = true;
				case 2: pad.left = true;
				case 3: pad.right = true;
				case 4: pad.a = true;
				case 5: pad.b = true;
				case 6: pad.start = true;
				case 7: pad.select = true;
				case 8: pad.cUp = true;
				case 9: pad.cDown = true;
				case 10: pad.cLeft = true;
				case 11: pad.cRight = true;
				default: {}
				}
			}
			game.SetPad(pad);
			game.RunFrame();
			{
				float[4096] abuf = ?;
				int32 an;
				while ((an = game.DrainAudio(&abuf[0], 4096)) > 0)
				{
					for (int i < an) { sumSq += (double)abuf[i] * abuf[i]; peak = Math.Max(peak, Math.Abs(abuf[i])); }
					audioCount += an;
					if (an < 4096) break;
				}
			}
			for (let s in o.shots)
			{
				if (s.frame != f) continue;
				SaveShot(gb, s.path);
				String d = scope .();
				Describe(gb, f, d);
				Console.WriteLine($"shot {s.path}: {d}");
			}
			// keep the audio ring from growing in headless runs: it drops the oldest data itself
		}
		sw.Stop();
		double secs = sw.ElapsedMilliseconds / 1000.0;
		String d = scope .();
		Describe(gb, o.frames, d);
		Console.WriteLine($"after {o.frames} frames: {d}");
		Console.WriteLine($"audio: {audioCount / 2} stereo samples ({(double)audioCount / 2 / GbApu.kOutRate:F2}s), rms={Math.Sqrt(sumSq / Math.Max(audioCount, 1)):F4} peak={peak:F4}");
		Console.WriteLine($"time {secs:F2}s = {o.frames / Math.Max(secs, 0.001):F1} fps");
		if (o.shotPath != null) SaveShot(gb, o.shotPath);
		Console.Out.Flush();
		return 0;
	}
}
