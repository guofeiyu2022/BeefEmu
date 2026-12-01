using System;
using System.Collections;
using SDL3;

namespace BeefEmu;

// On-screen text drawn over the picture with SDL_ttf: the F1 shortcut list and short toasts ("Scaling: ..."). Text is drawn
// in window pixels (not scaled with the game picture) and rendered into textures only when it changes.
class Overlay
{
	// one row of the help panel: a heading, a spacer, or a key / description pair
	struct Line
	{
		public SDL_Texture* key;
		public int32 keyW, keyH;
		public SDL_Texture* desc;
		public int32 descW, descH;
		public bool heading;
		public bool spacer;
	}

	SDL_Renderer* mRenderer;
	TTF_Font* mFont;
	TTF_Font* mFontBig;
	List<Line> mHelp = new .() ~ delete _;
	SDL_Texture* mToastTex;
	int32 mToastW, mToastH;
	double mToastUntil;
	public bool mShowHelp;

	public bool Available => mFont != null;

	static SDL_Color Col(uint8 r, uint8 g, uint8 b, uint8 a) { SDL_Color c = default; c.r = r; c.g = g; c.b = b; c.a = a; return c; }
	static SDL_FRect R(int32 x, int32 y, int32 w, int32 h) { SDL_FRect r = default; r.x = x; r.y = y; r.w = w; r.h = h; return r; }

	public this(SDL_Renderer* renderer)
	{
		mRenderer = renderer;
		if (!TTF.TTF_Init()) return;
		String[5] candidates = .("C:/Windows/Fonts/segoeui.ttf", "C:/Windows/Fonts/arial.ttf", "C:/Windows/Fonts/msyh.ttc", "C:/Windows/Fonts/simsun.ttc", "C:/Windows/Fonts/consola.ttf");
		for (let path in candidates)
		{
			if (!System.IO.File.Exists(path)) continue;
			mFont = TTF.TTF_OpenFont(path.CStr(), 16.0f);
			if (mFont == null) continue;
			mFontBig = TTF.TTF_OpenFont(path.CStr(), 20.0f);
			break;
		}
	}

	public ~this()
	{
		ClearHelp();
		if (mToastTex != null) SDL.SDL_DestroyTexture(mToastTex);
		if (mFont != null) TTF.TTF_CloseFont(mFont);
		if (mFontBig != null) TTF.TTF_CloseFont(mFontBig);
		TTF.TTF_Quit();
	}

	void ClearHelp()
	{
		for (let l in mHelp)
		{
			if (l.key != null) SDL.SDL_DestroyTexture(l.key);
			if (l.desc != null) SDL.SDL_DestroyTexture(l.desc);
		}
		mHelp.Clear();
	}

	SDL_Texture* MakeText(TTF_Font* font, StringView text, SDL_Color color, out int32 w, out int32 h)
	{
		w = 0;
		h = 0;
		if (text.IsEmpty || font == null) return null;
		String s = scope .(text);
		SDL_Surface* surf = TTF.TTF_RenderText_Blended(font, s.CStr(), (SDL_Size)s.Length, color);
		if (surf == null) return null;
		let tex = SDL.SDL_CreateTextureFromSurface(mRenderer, surf);
		SDL.SDL_DestroySurface(surf);
		if (tex != null)
		{
			float fw = 0, fh = 0;
				SDL.SDL_GetTextureSize(tex, &fw, &fh);
				w = (int32)fw;
				h = (int32)fh;
		}
		return tex;
	}

	// Rebuilds the shortcut list; `gameName` selects the controls of the running core.
	void BuildHelp(StringView gameName)
	{
		ClearHelp();
		let white = Col(255, 255, 255, 255);
		let gold = Col(255, 214, 102, 255);
		let cyan = Col(120, 220, 240, 255);

		void Heading(StringView t)
		{
			Line l = default;
			l.heading = true;
			l.key = MakeText(mFontBig, t, gold, out l.keyW, out l.keyH);
			mHelp.Add(l);
		}
		void Gap() { Line l = default; l.spacer = true; mHelp.Add(l); }
		void Row(StringView key, StringView desc)
		{
			Line l = default;
			l.key = MakeText(mFont, key, cyan, out l.keyW, out l.keyH);
			l.desc = MakeText(mFont, desc, white, out l.descW, out l.descH);
			mHelp.Add(l);
		}

		bool n64 = gameName == "Nintendo 64";
		bool ps1 = gameName == "PlayStation";
		bool sfc = gameName == "Super Famicom";
		bool gba = gameName == "Game Boy Advance";
		bool gb = gameName.StartsWith("Game Boy ") && !gba;

		Heading("BeefEmu hotkeys");
		Gap();
		Row("F1", "Show / hide this help");
		Row("Ctrl+O", "Open a game (ROM / disc)");
		Row("F5", "Reset");
		Row("Tab (hold)", "Fast-forward: no speed limit, sound muted");
		Row("F2", "Window size: default scale / native size");
		Row("F4", "Scaling filter: sharp bilinear / bilinear / nearest / pixel-art / bicubic / CRT / LCD / xBR");
		Row("F6", "Integer scaling on / off");
		if (n64) Row("F3", "Switch the RDP renderer: GPU / CPU");
		if (n64) Row("F7", "N64 internal resolution: 1x / 2x / 4x (GPU renderer)");
		Row("Esc", "Quit");
		Gap();

		String title = scope .("Controls");
		if (!gameName.IsEmpty) { title.Append(" - "); title.Append(gameName); }
		Heading(title);
		Gap();
		if (n64)
		{
			Row("Arrow keys", "Analog stick (hold Left Shift for fine movement)");
			Row("X / Z", "A / B");
			Row("A / S", "L / R");
			Row("Backspace / Right Shift", "Z trigger");
			Row("Enter", "Start");
			Row("I  J  K  L", "C-Up / C-Left / C-Down / C-Right");
			Row("T  F  G  H", "D-pad Up / Left / Down / Right");
		}
		else if (ps1)
		{
			Row("Arrow keys", "D-pad");
			Row("Z / X", "Cross / Circle");
			Row("C / D", "Square / Triangle");
			Row("A / S", "L1 / R1");
			Row("Q / W", "L2 / R2");
			Row("Enter", "Start");
			Row("Backspace / Right Shift", "Select");
		}
		else if (sfc)
		{
			Row("Arrow keys", "D-pad");
			Row("X / Z", "A / B");
			Row("D / C", "X / Y");
			Row("A / S", "L / R");
			Row("Enter", "Start");
			Row("Backspace / Right Shift", "Select");
		}
		else if (gba)
		{
			Row("Arrow keys", "D-pad");
			Row("X / Z", "A / B");
			Row("A / S", "L / R");
			Row("Enter", "Start");
			Row("Backspace / Right Shift", "Select");
		}
		else
		{
			Row("Arrow keys", "D-pad");
			Row("X / Z", "A / B");
			Row("Enter", "Start");
			Row("Backspace / Right Shift", "Select");
			if (gb) Row("I  J  K  L", "Tilt (Kirby Tilt 'n' Tumble; the arrow keys tilt too)");
		}
	}

	public void ToggleHelp(StringView gameName)
	{
		mShowHelp = !mShowHelp;
		if (mShowHelp && mHelp.Count == 0) BuildHelp(gameName);
	}

	public void InvalidateHelp() { ClearHelp(); }

	public void Toast(StringView text, double nowMs)
	{
		if (mToastTex != null) { SDL.SDL_DestroyTexture(mToastTex); mToastTex = null; }
		mToastTex = MakeText(mFont, text, Col(255, 255, 255, 255), out mToastW, out mToastH);
		mToastUntil = nowMs + 1800;
	}

	// Call after the picture is drawn and before RenderPresent. The renderer's logical size is switched off while drawing so
	// the text is placed in real window pixels, and restored afterwards.
	public void Draw(int32 logicalW, int32 logicalH, bool integer, double nowMs, StringView gameName)
	{
		bool toast = mToastTex != null && nowMs < mToastUntil;
		if (!mShowHelp && !toast) return;
		if (mShowHelp && mHelp.Count == 0) BuildHelp(gameName);

		SDL.SDL_SetRenderLogicalPresentation(mRenderer, 0, 0, .SDL_LOGICAL_PRESENTATION_DISABLED);
		int32 outW = 0, outH = 0;
		SDL.SDL_GetRenderOutputSize(mRenderer, &outW, &outH);
		SDL.SDL_SetRenderDrawBlendMode(mRenderer, (SDL_BlendMode)SDL.SDL_BLENDMODE_BLEND);

		if (mShowHelp)
		{
			const int32 gap = 28;
			const int32 rowGap = 1;
			const int32 spacer = 6;
			int32 keyCol = 0, descCol = 0, headW = 0, ph = 0;
			for (let l in mHelp)
			{
				if (l.spacer) { ph += spacer; continue; }
				if (l.heading) { headW = Math.Max(headW, l.keyW); ph += l.keyH + rowGap; continue; }
				keyCol = Math.Max(keyCol, l.keyW);
				descCol = Math.Max(descCol, l.descW);
				ph += Math.Max(l.keyH, l.descH) + rowGap;
			}
			int32 pw = Math.Max(headW, keyCol + gap + descCol);
			int32 pad = 14;
			int32 panelX = Math.Max(0, (outW - pw) / 2 - pad);
			int32 panelY = Math.Max(0, (outH - ph) / 2 - pad);
			SDL_FRect panel = R(panelX, panelY, Math.Min(outW, pw + pad * 2), Math.Min(outH, ph + pad * 2));
			SDL.SDL_SetRenderDrawColor(mRenderer, 8, 10, 24, 220);
			SDL.SDL_RenderFillRect(mRenderer, &panel);
			SDL.SDL_SetRenderDrawColor(mRenderer, 255, 214, 102, 255);
			SDL.SDL_RenderRect(mRenderer, &panel);
			int32 y = panelY + pad;
			for (let l in mHelp)
			{
				if (l.spacer) { y += spacer; continue; }
				if (l.heading)
				{
					if (l.key != null) { SDL_FRect d = R(panelX + pad, y, l.keyW, l.keyH); SDL.SDL_RenderTexture(mRenderer, l.key, null, &d); }
					y += l.keyH + rowGap;
					continue;
				}
				if (l.key != null) { SDL_FRect d = R(panelX + pad, y, l.keyW, l.keyH); SDL.SDL_RenderTexture(mRenderer, l.key, null, &d); }
				if (l.desc != null) { SDL_FRect d = R(panelX + pad + keyCol + gap, y, l.descW, l.descH); SDL.SDL_RenderTexture(mRenderer, l.desc, null, &d); }
				y += Math.Max(l.keyH, l.descH) + rowGap;
			}
		}

		if (toast)
		{
			SDL_FRect bg = R(10, 10, mToastW + 20, mToastH + 10);
			SDL.SDL_SetRenderDrawColor(mRenderer, 0, 0, 0, 170);
			SDL.SDL_RenderFillRect(mRenderer, &bg);
			SDL_FRect dst = R(20, 15, mToastW, mToastH);
			SDL.SDL_RenderTexture(mRenderer, mToastTex, null, &dst);
		}

		SDL.SDL_SetRenderDrawBlendMode(mRenderer, (SDL_BlendMode)SDL.SDL_BLENDMODE_NONE);
		SDL.SDL_SetRenderLogicalPresentation(mRenderer, logicalW, logicalH, integer ? .SDL_LOGICAL_PRESENTATION_INTEGER_SCALE : .SDL_LOGICAL_PRESENTATION_LETTERBOX);
	}
}
