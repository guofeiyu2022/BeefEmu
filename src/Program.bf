using System;
using System.IO;
using System.Collections;
using System.Diagnostics;
using SDL3;
using BeefEmu.FC;
using BeefEmu.GBA;
using BeefEmu.GB;
using BeefEmu.SFC;
using BeefEmu.PS1;
using BeefEmu.N64;
using BeefEmu.Vk;

namespace BeefEmu;

class Program
{
	static void Usage()
	{
		Console.WriteLine("BeefEmu - Famicom, Game Boy / Game Boy Color, Game Boy Advance and Nintendo 64 emulator, Beef ports of the ares cores");
		Console.WriteLine("usage: BeefEmu [rom.nes|rom.gb|rom.gbc|rom.gba|rom.z64] [options]   (no ROM: an open-file dialog appears)");
		Console.WriteLine("  --scale <n>       window scale (default 3 for NES, 4 for GBA)");
		Console.WriteLine("  --bios <file>     GBA BIOS (default: bios/bios.bin next to the executable)");
		Console.WriteLine("  --test <frames>   headless: run N frames (NES: blargg $6000 result, GBA: r12 of jsmolka/gba-tests, 0 = pass)");
		Console.WriteLine("  --shot <png>      with --test: save the last frame");
		Console.WriteLine("NES options:");
		Console.WriteLine("  --pal             force PAL timing (default NTSC)");
		Console.WriteLine("  --prgram          give boards 8 KB PRG-RAM if the header has none");
		Console.WriteLine("  --autostart       with --test: tap Start periodically");
		Console.WriteLine("  --wav <file>      with --test: write audio as 48 kHz mono WAV, print RMS/peak");
		Console.WriteLine("  --text            with --test: print the nametable as text (blargg on-screen results)");
		Console.WriteLine("  --match <png>     with --test: find the emulated frame closest to an ares screenshot (283x242)");
		Console.WriteLine("  --nestest <log>   run nestest.nes from $C000 and diff every instruction against nestest.log");
		Console.WriteLine("GBA options (debugging): --regs --prof --sample --no-batch --trace-io --trace-timer --trace-flash");
		Console.WriteLine("  --trace-from <frame> <count> [--trace-pc HEX] [--trace-r1 LO HI]  --count-pc HEX");
		Console.WriteLine("Game Boy / Game Boy Color options (with --test): --press <button>:<from>[-<to>] (up down left right a b start select cup cdown cleft cright; repeatable),");
		Console.WriteLine("  --shot-at <frame>:<png> (repeatable), --gbselftest (run the built-in SM83 / mapper / EEPROM checks). Saves: <rom>.sav / .rtc, never written by --test.");
		Console.WriteLine("Vulkan: --vktest (self-check of the Vulkan compute wrapper: lists GPUs, runs compute smoke tests; env VK_DEVICE=<index>, VK_VALIDATE=1)");
		Console.WriteLine("keys: arrows, Z=B, X=A, A=L, S=R (GBA), Backspace/RShift=Select, Enter=Start, Tab (hold)=fast-forward, F5=reset, F2=toggle default/native window size, F4=scaling filter (sharp bilinear / bilinear / nearest / pixel-art Scale2x / bicubic / CRT scanlines / LCD grid / xBR), F6=integer scale on/off, F3=N64 GPU/CPU renderer, F7=N64 internal resolution 1x/2x/4x, Ctrl+O=open ROM, Esc=quit");
		Console.WriteLine("  Game Boy Color: Kirby Tilt 'n' Tumble (MBC7) tilt = I/J/K/L (up/left/down/right)");
	}

	static uint32 HexArg(String s) => (uint32)int64.Parse(s, .HexNumber).GetValueOrDefault();

	public static int Main(String[] args)
	{
		String romPath = null;
		String biosPath = null;
		bool pal = false;
		int32 scale = 0;
		int32 testFrames = 0;
		String shotPath = null;
		String wavPath = null;
		bool autoStart = false;
		bool textDump = false;
		String nestestLog = null;
		String matchPng = null;
		let gbaOpt = scope GbaTestOptions();
		let gbOpt = scope GbTestOptions();
		bool gbSelfTest = false;
		bool vkTest = false;
		bool ps1Test = false;

		for (int i = 0; i < args.Count; i++)
		{
			let a = args[i];
			if (a == "--pal") pal = true;
			else if (a == "--prgram") Board.sForcePrgRam = true;
			else if (a == "--scale" && i + 1 < args.Count) { if (int32.Parse(args[++i]) case .Ok(let v)) scale = v; }
			else if (a == "--test" && i + 1 < args.Count) { if (int32.Parse(args[++i]) case .Ok(let v)) testFrames = v; }
			else if (a == "--shot" && i + 1 < args.Count) shotPath = args[++i];
			else if (a == "--wav" && i + 1 < args.Count) wavPath = args[++i];
			else if (a == "--bios" && i + 1 < args.Count) biosPath = args[++i];
			else if (a == "--autostart") autoStart = true;
			else if (a == "--text") textDump = true;
			else if (a == "--match" && i + 1 < args.Count) matchPng = args[++i];
			else if (a == "--nestest" && i + 1 < args.Count) nestestLog = args[++i];
			else if (a == "--regs") gbaOpt.showRegs = true;
			else if (a == "--prof") gbaOpt.profile = true;
			else if (a == "--sample") gbaOpt.sample = true;
			else if (a == "--no-batch") GbaCpu.sNoBatch = true;
			else if (a == "--trace-io") GbaCpu.sTraceIo = true;
			else if (a == "--trace-timer") GbaCpu.sTraceTimer = true;
			else if (a == "--trace-flash") BeefEmu.GBA.Cartridge.sTrace = true;
			else if (a == "--count-pc" && i + 1 < args.Count) gbaOpt.countPc = HexArg(args[++i]);
			else if (a == "--trace-pc" && i + 1 < args.Count) gbaOpt.tracePc = HexArg(args[++i]);
			else if (a == "--trace-r1" && i + 2 < args.Count) { gbaOpt.traceR1Lo = HexArg(args[++i]); gbaOpt.traceR1Hi = HexArg(args[++i]); }
			else if (a == "--trace-from" && i + 2 < args.Count)
			{
				if (int32.Parse(args[++i]) case .Ok(let v)) gbaOpt.traceFrom = v;
				if (int32.Parse(args[++i]) case .Ok(let v2)) gbaOpt.traceCount = v2;
			}
			else if (a == "--press" && i + 1 < args.Count) { if (!gbOpt.AddPress(args[++i])) { Console.WriteLine($"bad --press {args[i]}"); return 1; } }
			else if (a == "--shot-at" && i + 1 < args.Count) { if (!gbOpt.AddShot(args[++i])) { Console.WriteLine($"bad --shot-at {args[i]}"); return 1; } }
			else if (a == "--gbselftest") gbSelfTest = true;
			else if (a == "--vktest") vkTest = true;
			else if (a == "--ps1test") ps1Test = true;
			else if (a == "--help" || a == "-h") { Usage(); return 0; }
			else if (!a.StartsWith("--")) romPath = a;
		}

		let fc = scope FcGame();
		let gba = scope GbaGame();
		let n64 = scope N64Game();
		let gb = scope GbGame();
		let sfc = scope SfcGame();
		let ps1g = scope Ps1Game();
		fc.mForcePal = pal;
		if (biosPath != null) { gba.mBiosPath.Set(biosPath); ps1g.mBiosPath.Set(biosPath); }

		if (gbSelfTest) return GbSelfTest.Run();
		if (vkTest) return VkTest.Run();

		if (ps1Test) return Ps1Tools.RunTest(biosPath != null ? (StringView?)biosPath : null, testFrames > 0 ? testFrames : 60);

		bool headless = testFrames > 0 || nestestLog != null || matchPng != null;
		if (headless)
		{
			if (romPath == null) { Usage(); return 1; }
			if (n64.Accepts(romPath)) return N64Tools.RunTest(romPath, testFrames);
			if (sfc.Accepts(romPath)) return SfcTools.RunTest(romPath, testFrames, shotPath != null ? shotPath : "");
			if (gb.Accepts(romPath))
			{
				gbOpt.frames = testFrames;
				gbOpt.shotPath = shotPath;
				return GbTools.RunTest(romPath, gbOpt);
			}
			if (gba.Accepts(romPath))
			{
				gbaOpt.frames = testFrames;
				gbaOpt.shotPath = shotPath;
				return GbaTools.RunTest(romPath, biosPath, gbaOpt);
			}

			// NES: never touch .sav files
			fc.mSaveEnabled = false;
			String error = scope .();
			if (!fc.Load(romPath, error))
			{
				Console.WriteLine($"load failed: {error}");
				return 1;
			}
			if (nestestLog != null) return FcTools.RunNestest(fc.mSys, nestestLog);
			if (matchPng != null) return FcTools.RunMatch(fc.mSys, testFrames > 0 ? testFrames : 3000, matchPng, autoStart);
			return FcTools.RunTest(fc.mSys, testFrames, shotPath, autoStart, wavPath, textDump);
		}

		return RunWindow(fc, gba, n64, gb, sfc, ps1g, romPath, scale);
	}

	// ---- window frontend ---------------------------------------------------------------------

	static IGame PickGame(IGame[] games, StringView path)
	{
		for (let g in games) if (g.Accepts(path)) return g;
		return null;
	}

	static int RunWindow(FcGame fc, GbaGame gba, N64Game n64, GbGame gb, SfcGame sfc, Ps1Game ps1g, String romArg, int32 scaleArg)
	{
		IGame[6] gameArray = .(fc, gba, n64, gb, sfc, ps1g);
		IGame[] games = scope IGame[6];
		games[0] = gameArray[0];
		games[1] = gameArray[1];
		games[2] = gameArray[2];
		games[3] = gameArray[3];
		games[4] = gameArray[4];
		games[5] = gameArray[5];

		if (!SDL.SDL_Init((SDL_InitFlags)(SDL.SDL_INIT_VIDEO | SDL.SDL_INIT_EVENTS | SDL.SDL_INIT_AUDIO)))
		{
			Console.WriteLine("SDL init failed");
			return 1;
		}

		int32 userScale = scaleArg;
		int32 curW = 256, curH = 240;
		// Size of the picture the filters work on: half of curW x curH when every pixel is doubled (the Super Famicom
		// core always outputs 512x448 although most games are 256x224), otherwise the full size.
		int32 srcW = 256, srcH = 240;
		uint32[] halfBuf = null;
		SDL_Window* window = SDL.SDL_CreateWindow("BeefEmu - Ctrl+O to open a ROM", curW * 3, curH * 3, (SDL_WindowFlags)0x20); // SDL_WINDOW_RESIZABLE
		// A game keyboard needs raw key presses: with text input active, an IME (e.g. Chinese Pinyin) swallows letter
		// keys such as Z and X (they arrive as "IME processing" keys and never reach the key state).
		SDL.SDL_StopTextInput(window);
		SDL_Renderer* renderer = SDL.SDL_CreateRenderer(window, null); // no vsync: the audio queue (or a timer) is the only clock
		var overlay = new Overlay(renderer);
		SDL_Texture* texture = null;

		SDL_AudioStream* stream = null;
		bool hasAudio = false;
		int32 devChannels = 0, devRate = 0;

		float[] drain = new float[16384];
		int16[] pcm = new int16[16384];
		defer { delete drain; delete pcm; }

		IGame current = null;
		let keys = SDL.SDL_GetKeyboardState(null);
		bool running = true;
		bool f5Prev = false;
		bool f2Prev = false;
		bool f3Prev = false;
		bool f7Prev = false;
		bool f9Prev = false;
		RdpRenderer.sGpuDefault = true; // N64: GPU renderer in the window, falls back to the CPU one when Vulkan is unavailable
		bool nativeSize = false; // F2 toggles between the default window size and the game's native picture size
		int32 defaultScale = 3;
		int32 filterMode = 7; // F4: 0 = nearest (no scaling filter), 1 = bilinear, 2 = sharp bilinear, ... 7 = xBR (default; falls back to Scale2x without Vulkan)
		bool integerScale = false; // F6: only whole-number window scales (black borders)
		bool f4Prev = false;
		bool f6Prev = false;
		bool f1Prev = false;
		SDL_Texture* sharpTex = null;
		SDL_Texture* pixTex = null; // filter 3: the picture after Scale2x twice (4x), drawn with the bilinear filter
		SDL_Texture* linTex = null; // filter 2: bilinear layer mixed over the sharp one
		SDL_Texture* bicTex = null; // filter 4: the picture after bicubic enlargement by a whole factor
		uint32[] bic1 = null;
		uint32[] bic2 = null;
		int32 bicK = 0;
		SDL_Texture* maskTex = null; // filters 5 and 6: scanline / LCD grid overlay (black with alpha), stretched over the picture
		int32 maskKind = 0, maskW = 0, maskH = 0;
		GpuXbr xbr = null; // filter 7: xBR on the GPU (created the first time the filter is selected)
		SDL_Texture* xbrTex = null;
		uint32[] xbrBuf = null;
		int32 xbrK = 0;
		uint32[] pix2 = null;
		uint32[] pix4 = null;
		int32 sharpK = 0;
		bool openPrev = false;
		bool wantOpen = false;
		bool titleDirty = true;
		String title = scope .();
		String status = scope .();
		Stopwatch clock = scope .();
		clock.Start();
		int64 frameCount = 0;
		int64 fpsStart = 0;
		double nextFrame = 0;
		bool fastForward = false; // Tab held: run as fast as possible
		int64 lastPresent = 0;
		double presentCost = 0; // smoothed ms spent converting, filtering and presenting one frame

		// (Re)creates the picture texture; the scale quality hint is read at creation time.
		void MakeTexture()
		{
			if (texture != null) SDL.SDL_DestroyTexture(texture);
			if (sharpTex != null) { SDL.SDL_DestroyTexture(sharpTex); sharpTex = null; }
			if (pixTex != null) { SDL.SDL_DestroyTexture(pixTex); pixTex = null; }
			if (linTex != null) { SDL.SDL_DestroyTexture(linTex); linTex = null; }
			if (bicTex != null) { SDL.SDL_DestroyTexture(bicTex); bicTex = null; }
			if (maskTex != null) { SDL.SDL_DestroyTexture(maskTex); maskTex = null; }
			delete bic1; bic1 = null;
			delete bic2; bic2 = null;
			if (xbrTex != null) { SDL.SDL_DestroyTexture(xbrTex); xbrTex = null; }
			delete xbrBuf; xbrBuf = null;
			xbrK = 0;
			bicK = 0;
			maskKind = 0;
			delete pix2; pix2 = null;
			delete pix4; pix4 = null;
			sharpK = 0;
			texture = SDL.SDL_CreateTexture(renderer, .SDL_PIXELFORMAT_ARGB8888, .SDL_TEXTUREACCESS_STREAMING, srcW, srcH);
			SDL.SDL_SetTextureScaleMode(texture, filterMode == 1 ? .SDL_SCALEMODE_LINEAR : .SDL_SCALEMODE_NEAREST);
		}

		StringView FilterName(int32 m)
		{
			switch (m)
			{
			case 0: return "nearest";
			case 1: return "bilinear";
			case 2: return "sharp bilinear";
			case 3: return "pixel-art (Scale2x)";
			case 4: return "bicubic";
			case 5: return "CRT scanlines";
			case 7: return "xBR";
			default: return "LCD grid";
			}
		}

		// Keeps the picture's aspect ratio (black bars) and, with F6, only whole-number scales.
		void ApplyPresentation()
		{
			SDL.SDL_SetRenderLogicalPresentation(renderer, curW, curH, integerScale ? .SDL_LOGICAL_PRESENTATION_INTEGER_SCALE : .SDL_LOGICAL_PRESENTATION_LETTERBOX);
		}

		// Makes the window, texture and audio device match the game that is about to run.
		void Activate(IGame g)
		{
			current = g;
			overlay.InvalidateHelp();
			int32 scale = userScale > 0 ? userScale : g.DefaultScale;
			defaultScale = scale;
			nativeSize = false;
			if (texture == null || g.Width != curW || g.Height != curH)
			{
				curW = g.Width;
				curH = g.Height;
				srcW = curW;
				srcH = curH;
				MakeTexture();
				SDL.SDL_SetWindowSize(window, curW * scale, curH * scale);
				// keep the picture's aspect ratio (black bars) when the user resizes the window
				ApplyPresentation();
			}
			if (!hasAudio || devChannels != g.AudioChannels || devRate != g.AudioRate)
			{
				if (hasAudio) SDL.SDL_DestroyAudioStream(stream);
				SDL_AudioSpec want = default;
				want.freq = g.AudioRate;
				want.format = .SDL_AUDIO_S16;
				want.channels = g.AudioChannels;
				stream = SDL.SDL_OpenAudioDeviceStream(SDL.SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK, &want, null, null);
				hasAudio = stream != null;
				devChannels = g.AudioChannels;
				devRate = g.AudioRate;
				if (hasAudio) SDL.SDL_ResumeAudioStreamDevice(stream);
			}
			else if (hasAudio) SDL.SDL_ClearAudioStream(stream);
		}

		bool LoadRom(StringView path)
		{
			status.Clear();
			let g = PickGame(games, path);
			if (g == null)
			{
				status.AppendF("unknown ROM type: {}", path);
				return false;
			}
			String error = scope .();
			if (!g.Load(path, error))
			{
				status.Set(error);
				return false;
			}
			// the other core's game is released (saves flushed) so only one runs at a time
			for (let o in games) if (o !== g && o.Loaded) o.Close();
			Activate(g);
			return true;
		}

		if (romArg != null) LoadRom(romArg);
		else wantOpen = true;

		while (running)
		{
			SDL_Event e = default;
			while (SDL.SDL_PollEvent(&e))
			{
				if (e.type == (uint32)SDL_EventType.SDL_EVENT_QUIT) running = false;
				if (e.type == (uint32)SDL_EventType.SDL_EVENT_KEY_DOWN && e.key.scancode == .SDL_SCANCODE_ESCAPE) running = false;
			}

			bool ctrl = keys[(int)SDL_Scancode.SDL_SCANCODE_LCTRL] || keys[(int)SDL_Scancode.SDL_SCANCODE_RCTRL];
			bool openKey = ctrl && keys[(int)SDL_Scancode.SDL_SCANCODE_O];
			if (openKey && !openPrev) wantOpen = true;
			openPrev = openKey;

			if (wantOpen)
			{
				wantOpen = false;
				var dlg = scope OpenFileDialog();
				dlg.Title = "Open ROM";
				dlg.SetFilter("ROM (*.nes;*.sfc;*.smc;*.gb;*.gbc;*.gba;*.z64;*.n64;*.v64;*.cue)|*.nes;*.sfc;*.smc;*.gb;*.gbc;*.gba;*.z64;*.n64;*.v64;*.cue|PlayStation disc (*.cue)|*.cue|SNES ROM (*.sfc;*.smc)|*.sfc;*.smc|NES ROM (*.nes)|*.nes|Game Boy / Color ROM (*.gb;*.gbc)|*.gb;*.gbc|GBA ROM (*.gba)|*.gba|N64 ROM (*.z64;*.n64;*.v64)|*.z64;*.n64;*.v64");
				if (dlg.ShowDialog() case .Ok(let res))
				{
					if (res == .OK && dlg.FileNames != null && dlg.FileNames.Count > 0)
						LoadRom(dlg.FileNames[0]);
				}
				nextFrame = clock.ElapsedMilliseconds;
				titleDirty = true;
			}

			if (current == null || !current.Loaded)
			{
				SDL.SDL_SetRenderDrawColor(renderer, 0x18, 0x18, 0x18, 255);
				SDL.SDL_RenderClear(renderer);
				SDL.SDL_RenderPresent(renderer);
				if (!status.IsEmpty && titleDirty)
				{
					String t = scope $"BeefEmu - {status}";
					SDL.SDL_SetWindowTitle(window, t.CStr());
					titleDirty = false;
				}
				SDL.SDL_Delay(16);
				continue;
			}

			if (titleDirty)
			{
				titleDirty = false;
				title.Clear();
				title.AppendF("BeefEmu - {}", Path.GetFileName(current.RomPath, .. scope .()));
				SDL.SDL_SetWindowTitle(window, title.CStr());
			}

			PadState pad = default;
			pad.up = keys[(int)SDL_Scancode.SDL_SCANCODE_UP];
			pad.down = keys[(int)SDL_Scancode.SDL_SCANCODE_DOWN];
			pad.left = keys[(int)SDL_Scancode.SDL_SCANCODE_LEFT];
			pad.right = keys[(int)SDL_Scancode.SDL_SCANCODE_RIGHT];
			pad.b = keys[(int)SDL_Scancode.SDL_SCANCODE_Z];
			pad.a = keys[(int)SDL_Scancode.SDL_SCANCODE_X];
			pad.l = keys[(int)SDL_Scancode.SDL_SCANCODE_A];
			pad.r = keys[(int)SDL_Scancode.SDL_SCANCODE_S];
			pad.select = keys[(int)SDL_Scancode.SDL_SCANCODE_BACKSPACE] || keys[(int)SDL_Scancode.SDL_SCANCODE_RSHIFT];
			pad.start = keys[(int)SDL_Scancode.SDL_SCANCODE_RETURN];
			pad.x = keys[(int)SDL_Scancode.SDL_SCANCODE_D];
			pad.y = keys[(int)SDL_Scancode.SDL_SCANCODE_C];
			pad.l2 = keys[(int)SDL_Scancode.SDL_SCANCODE_Q];
			pad.r2 = keys[(int)SDL_Scancode.SDL_SCANCODE_W];
			pad.cUp = keys[(int)SDL_Scancode.SDL_SCANCODE_I];
			pad.cLeft = keys[(int)SDL_Scancode.SDL_SCANCODE_J];
			pad.cDown = keys[(int)SDL_Scancode.SDL_SCANCODE_K];
			pad.cRight = keys[(int)SDL_Scancode.SDL_SCANCODE_L];
			pad.dUp = keys[(int)SDL_Scancode.SDL_SCANCODE_T];
			pad.dLeft = keys[(int)SDL_Scancode.SDL_SCANCODE_F];
			pad.dDown = keys[(int)SDL_Scancode.SDL_SCANCODE_G];
			pad.dRight = keys[(int)SDL_Scancode.SDL_SCANCODE_H];
			pad.slow = keys[(int)SDL_Scancode.SDL_SCANCODE_LSHIFT];
			fastForward = keys[(int)SDL_Scancode.SDL_SCANCODE_TAB];
			current.SetPad(pad);

			bool f5 = keys[(int)SDL_Scancode.SDL_SCANCODE_F5];
			if (f5 && !f5Prev) current.Reset();
			f5Prev = f5;

			bool f3 = keys[(int)SDL_Scancode.SDL_SCANCODE_F3];
			if (f3 && !f3Prev)
			{
				if (let g = current as N64Game) g.ToggleGpu();
			}
			f3Prev = f3;

			bool f7 = keys[(int)SDL_Scancode.SDL_SCANCODE_F7];
			if (f7 && !f7Prev)
			{
				if (let g = current as N64Game)
				{
					int32 factor = g.CycleUpscale();
					if (factor == 0) overlay.Toast("N64 resolution: needs the GPU renderer (F3)", clock.ElapsedMilliseconds);
					else overlay.Toast(factor == 1 ? "N64 resolution: 1x (native)" : (factor == 2 ? "N64 resolution: 2x" : "N64 resolution: 4x"), clock.ElapsedMilliseconds);
				}
			}
			f7Prev = f7;

			// F9 (undocumented): N64 video-interface filters on the GPU / on the CPU
			bool f9 = keys[(int)SDL_Scancode.SDL_SCANCODE_F9];
			if (f9 && !f9Prev && current is N64Game)
			{
				Vi.sGpuVi = !Vi.sGpuVi;
				overlay.Toast(Vi.sGpuVi ? "N64 VI filters: GPU" : "N64 VI filters: CPU", clock.ElapsedMilliseconds);
			}
			f9Prev = f9;

			bool f2 = keys[(int)SDL_Scancode.SDL_SCANCODE_F2];
			if (f2 && !f2Prev)
			{
				nativeSize = !nativeSize;
				int32 s = nativeSize ? 1 : defaultScale;
				SDL.SDL_SetWindowSize(window, curW * s, curH * s);
			}
			f2Prev = f2;

			bool f1 = keys[(int)SDL_Scancode.SDL_SCANCODE_F1];
			if (f1 && !f1Prev) overlay.ToggleHelp(current.Name);
			f1Prev = f1;

			bool f4 = keys[(int)SDL_Scancode.SDL_SCANCODE_F4];
			if (f4 && !f4Prev)
			{
				filterMode = (filterMode + 1) % 8;
				MakeTexture();
				if (filterMode == 7 && xbr == null)
				{
					xbr = new GpuXbr();
					xbr.Init();
				}
				if (filterMode == 7 && !xbr.Ready)
					overlay.Toast("Scaling: xBR needs Vulkan, using pixel-art (Scale2x)", clock.ElapsedMilliseconds);
				else
				overlay.Toast(scope $"Scaling: {FilterName(filterMode)}", clock.ElapsedMilliseconds);
			}
			f4Prev = f4;

			bool f6 = keys[(int)SDL_Scancode.SDL_SCANCODE_F6];
			if (f6 && !f6Prev)
			{
				integerScale = !integerScale;
				ApplyPresentation();
				overlay.Toast(integerScale ? "Integer scaling: on" : "Integer scaling: off", clock.ElapsedMilliseconds);
			}
			f6Prev = f6;

			current.RunFrame();

			// the picture size can change while a game runs (N64: internal resolution, PAL/NTSC, GPU renderer falling back to the CPU one)
			if (current.Width != curW || current.Height != curH)
			{
				curW = current.Width;
				curH = current.Height;
				srcW = curW;
				srcH = curH;
				MakeTexture();
				ApplyPresentation();
			}

			// Tab held (fast-forward): presenting a frame can cost several ms (filters, remote desktop), so it is limited to
			// about 20% of the time: interval = 5x the measured cost, between 16 ms (~60 Hz) and 100 ms
			double presentInterval = Math.Clamp(presentCost * 5.0, 16.0, 100.0);
			bool present = !fastForward || (clock.ElapsedMilliseconds - lastPresent >= presentInterval);
			if (present)
			{
				lastPresent = clock.ElapsedMilliseconds;
				int64 presentStart = clock.ElapsedMicroseconds;
				defer
				{
					double ms = (clock.ElapsedMicroseconds - presentStart) / 1000.0;
					presentCost = presentCost * 0.9 + ms * 0.1;
				}
				bool dbl = filterMode != 0 && (curW & 1) == 0 && (curH & 1) == 0 && PixelScale.IsDoubled(current.Pixels, curW, curH);
				int32 wantW = dbl ? curW / 2 : curW, wantH = dbl ? curH / 2 : curH;
				if (wantW != srcW || wantH != srcH)
				{
					srcW = wantW;
					srcH = wantH;
					MakeTexture();
				}
				uint32* srcPix = current.Pixels;
				if (dbl)
				{
					if (halfBuf == null || halfBuf.Count != srcW * srcH) { delete halfBuf; halfBuf = new uint32[srcW * srcH]; }
					PixelScale.Halve(current.Pixels, curW, curH, &halfBuf[0]);
					srcPix = &halfBuf[0];
				}

				SDL.SDL_UpdateTexture(texture, null, srcPix, srcW * 4);
				SDL.SDL_RenderClear(renderer);

				// xBR (filter 7) needs the GPU: without it the pixel-art path below stands in
				int32 eff = filterMode;
				if (eff == 7 && xbr == null)
				{
					xbr = new GpuXbr();
					xbr.Init();
				}
				if (eff == 7 && (xbr == null || !xbr.Ready)) eff = 3;

				// Sharp bilinear: scale up by a whole number with nearest (crisp pixels), then let the bilinear filter
				// do only the small remaining fraction, so edges stay sharp without uneven pixel widths.
				bool sharp = false;
				// Pixel-art enlargement (Scale2x twice) for small 2D pictures; large ones (PlayStation 640x480) fall through
				// to the plain path below because 4x of them would cost too much per frame on the CPU.
				if (eff == 3 && srcW * 4 <= 2048 && srcH * 4 <= 2048)
				{
					if (pixTex == null)
					{
						pix2 = new uint32[srcW * 2 * srcH * 2];
						pix4 = new uint32[srcW * 4 * srcH * 4];
						pixTex = SDL.SDL_CreateTexture(renderer, .SDL_PIXELFORMAT_ARGB8888, .SDL_TEXTUREACCESS_STREAMING, srcW * 4, srcH * 4);
						SDL.SDL_SetTextureScaleMode(pixTex, .SDL_SCALEMODE_LINEAR);
					}
					PixelScale.Scale2x(srcPix, srcW, srcH, &pix2[0]);
					PixelScale.Scale2x(&pix2[0], srcW * 2, srcH * 2, &pix4[0]);
					SDL.SDL_UpdateTexture(pixTex, null, &pix4[0], srcW * 4 * 4);
					SDL.SDL_RenderTexture(renderer, pixTex, null, null);
					sharp = true;
				}
				if (eff == 7)
				{
					// xBR-lv2 enlarged by a whole factor on the GPU, then bilinear to the window
					int32 outW = 0, outH = 0;
					SDL.SDL_GetRenderOutputSize(renderer, &outW, &outH);
					float fit = Math.Min((float)outW / srcW, (float)outH / srcH);
					int32 k = Math.Min(Math.Max(2, (int32)Math.Ceiling(fit)), 4);
					if (fit > 1.0f && srcW * k <= 2048 && srcH * k <= 2048 && srcW * srcH <= 640 * 480)
					{
						if (xbrTex == null || xbrK != k)
						{
							if (xbrTex != null) SDL.SDL_DestroyTexture(xbrTex);
							delete xbrBuf;
							xbrBuf = new uint32[srcW * k * srcH * k];
							xbrTex = SDL.SDL_CreateTexture(renderer, .SDL_PIXELFORMAT_ARGB8888, .SDL_TEXTUREACCESS_STREAMING, srcW * k, srcH * k);
							SDL.SDL_SetTextureScaleMode(xbrTex, .SDL_SCALEMODE_LINEAR);
							xbrK = k;
						}
						if (xbr.Enlarge(srcPix, srcW, srcH, k, &xbrBuf[0]))
						{
							SDL.SDL_UpdateTexture(xbrTex, null, &xbrBuf[0], srcW * k * 4);
							SDL.SDL_RenderTexture(renderer, xbrTex, null, null);
							sharp = true;
						}
					}
				}
				if (filterMode == 4)
				{
					// Catmull-Rom enlargement by a whole factor (the next whole number above the window scale, at most 4), then bilinear to the window
					int32 outW = 0, outH = 0;
					SDL.SDL_GetRenderOutputSize(renderer, &outW, &outH);
					float fit = Math.Min((float)outW / srcW, (float)outH / srcH);
					int32 k = Math.Min(Math.Max(2, (int32)Math.Ceiling(fit)), 4);
					if (fit > 1.0f && srcW * k <= 2048 && srcH * k <= 2048)
					{
						if (bicTex == null || bicK != k)
						{
							if (bicTex != null) SDL.SDL_DestroyTexture(bicTex);
							delete bic1;
							delete bic2;
							bic1 = new uint32[srcW * k * srcH];
							bic2 = new uint32[srcW * k * srcH * k];
							bicTex = SDL.SDL_CreateTexture(renderer, .SDL_PIXELFORMAT_ARGB8888, .SDL_TEXTUREACCESS_STREAMING, srcW * k, srcH * k);
							SDL.SDL_SetTextureScaleMode(bicTex, .SDL_SCALEMODE_LINEAR);
							bicK = k;
						}
						PixelScale.Bicubic(srcPix, srcW, srcH, k, &bic1[0], &bic2[0]);
						SDL.SDL_UpdateTexture(bicTex, null, &bic2[0], srcW * k * 4);
						SDL.SDL_RenderTexture(renderer, bicTex, null, null);
						sharp = true;
					}
				}
				// filters 5 (CRT) and 6 (LCD) use the sharp bilinear picture as their base and add an overlay below
				if (filterMode == 2 || filterMode == 5 || filterMode == 6)
				{
					int32 outW = 0, outH = 0;
					SDL.SDL_GetRenderOutputSize(renderer, &outW, &outH);
					float fit = Math.Min((float)outW / srcW, (float)outH / srcH);
					if (integerScale) fit = Math.Max(1.0f, Math.Floor(fit));
					if (fit > 1.0f)
					{
						// Nearest to a whole-number step (at least 2x: 1x would be plain bilinear) then bilinear to the window: edges get a
						// short transition. A translucent plain-bilinear layer on top softens it further, between "sharp" and bilinear.
						int32 k = Math.Min(Math.Max(2, (int32)Math.Round(fit * 0.5f)), Math.Max(1, 4096 / srcW));
						if (k != sharpK)
						{
							if (sharpTex != null) SDL.SDL_DestroyTexture(sharpTex);
							sharpTex = SDL.SDL_CreateTexture(renderer, .SDL_PIXELFORMAT_ARGB8888, .SDL_TEXTUREACCESS_TARGET, srcW * k, srcH * k);
							SDL.SDL_SetTextureScaleMode(sharpTex, .SDL_SCALEMODE_LINEAR);
							sharpK = k;
						}
						if (sharpTex != null)
						{
							SDL.SDL_SetRenderTarget(renderer, sharpTex);
							SDL.SDL_RenderTexture(renderer, texture, null, null);
							SDL.SDL_SetRenderTarget(renderer, null);
							SDL.SDL_RenderTexture(renderer, sharpTex, null, null);
							if (linTex == null)
							{
								linTex = SDL.SDL_CreateTexture(renderer, .SDL_PIXELFORMAT_ARGB8888, .SDL_TEXTUREACCESS_STREAMING, srcW, srcH);
								SDL.SDL_SetTextureScaleMode(linTex, .SDL_SCALEMODE_LINEAR);
								SDL.SDL_SetTextureBlendMode(linTex, (SDL_BlendMode)SDL.SDL_BLENDMODE_BLEND);
								SDL.SDL_SetTextureAlphaMod(linTex, 110);
							}
							SDL.SDL_UpdateTexture(linTex, null, srcPix, srcW * 4);
							SDL.SDL_RenderTexture(renderer, linTex, null, null);
							sharp = true;
						}
					}
				}
				if (!sharp) SDL.SDL_RenderTexture(renderer, texture, null, null);
				if (filterMode == 5 || filterMode == 6)
				{
					// CRT: 4 rows of the mask per source line (dark at the edges of a line); LCD: a 3x3 block per source pixel with a dark right column / bottom row
					int32 mw = filterMode == 5 ? 1 : srcW * 3;
					int32 mh = filterMode == 5 ? srcH * 4 : srcH * 3;
					if (mw <= 4096 && mh <= 4096)
					{
						if (maskTex == null || maskKind != filterMode || maskW != mw || maskH != mh)
						{
							if (maskTex != null) SDL.SDL_DestroyTexture(maskTex);
							uint32[] mask = new uint32[mw * mh];
							for (int32 y < mh)
								for (int32 x < mw)
								{
									uint32 a;
									if (filterMode == 5)
										a = (y & 3) == 0 || (y & 3) == 3 ? 100U : 28U;
									else
									{
										bool col = x % 3 == 2, row = y % 3 == 2;
										a = col && row ? 110U : (col || row ? 70U : 0U);
									}
									mask[y * mw + x] = a << 24;
								}
							maskTex = SDL.SDL_CreateTexture(renderer, .SDL_PIXELFORMAT_ARGB8888, .SDL_TEXTUREACCESS_STATIC, mw, mh);
							SDL.SDL_UpdateTexture(maskTex, null, &mask[0], mw * 4);
							SDL.SDL_SetTextureScaleMode(maskTex, .SDL_SCALEMODE_LINEAR);
							SDL.SDL_SetTextureBlendMode(maskTex, (SDL_BlendMode)SDL.SDL_BLENDMODE_BLEND);
							delete mask;
							maskKind = filterMode;
							maskW = mw;
							maskH = mh;
						}
						SDL.SDL_RenderTexture(renderer, maskTex, null, null);
					}
				}
				overlay.Draw(curW, curH, integerScale, clock.ElapsedMilliseconds, current.Name);
				SDL.SDL_RenderPresent(renderer);
			}

			// audio: interleaved floats -> 16-bit queue
			int32 count;
			while ((count = current.DrainAudio(drain.CArray(), 16384)) > 0)
			{
				if (hasAudio && !fastForward) // fast-forward drops the audio instead of piling it up in the queue
				{
					for (int i < count)
					{
						float s = drain[i];
						if (s > 1.0f) s = 1.0f;
						if (s < -1.0f) s = -1.0f;
						pcm[i] = (int16)(s * 32767.0f);
					}
					SDL.SDL_PutAudioStreamData(stream, pcm.CArray(), (int32)(count * 2));
				}
				if (count < 16384) break;
			}

			if (fastForward)
			{
				// no speed limit; restart the frame timer so releasing Tab does not run frames to "catch up"
				nextFrame = clock.ElapsedMilliseconds;
			}
			else if (hasAudio)
			{
				// pace by audio: keep roughly 3 frames queued (bytes per frame = rate / 60 * channels * 2)
				uint32 limit = (uint32)(devRate / 60 * devChannels * 2 * 3);
				while (running && (uint32)SDL.SDL_GetAudioStreamQueued(stream) > limit)
					SDL.SDL_Delay(1);
			}
			else
			{
				nextFrame += current.FrameMs;
				while (clock.ElapsedMilliseconds < nextFrame) SDL.SDL_Delay(1);
			}

			frameCount++;
			if (clock.ElapsedMilliseconds - fpsStart >= 1000)
			{
				double fps = frameCount * 1000.0 / (clock.ElapsedMilliseconds - fpsStart);
				String t = scope $"{title} - {fps:F1} fps{(fastForward ? " (fast-forward)" : "")} - {FilterName(filterMode)}{(integerScale ? ", integer scale" : "")}";
				if (let g = current as N64Game)
				{
					String label = scope .();
					g.RendererLabel(label);
					t.AppendF(" - {}", label);
				}
				SDL.SDL_SetWindowTitle(window, t.CStr());
				frameCount = 0;
				fpsStart = clock.ElapsedMilliseconds;
			}
		}

		for (let g in games) g.Close(); // flush battery RAM / .sav / .rtc
		if (hasAudio) SDL.SDL_DestroyAudioStream(stream);
		if (texture != null) SDL.SDL_DestroyTexture(texture);
		if (sharpTex != null) SDL.SDL_DestroyTexture(sharpTex);
		if (pixTex != null) SDL.SDL_DestroyTexture(pixTex);
		if (linTex != null) SDL.SDL_DestroyTexture(linTex);
		delete pix2;
		delete pix4;
		delete halfBuf;
		if (xbrTex != null) SDL.SDL_DestroyTexture(xbrTex);
		delete xbrBuf;
		delete xbr;
		delete overlay;
		SDL.SDL_DestroyRenderer(renderer);
		SDL.SDL_DestroyWindow(window);
		SDL.SDL_Quit();
		return 0;
	}
}
