local Element = require('elements/Element')

---@alias ButtonProps {icon: string; on_click?: function; is_clickable?: boolean; anchor_id?: string; active?: boolean; badge?: string|number; foreground?: string; background?: string; tooltip?: string}

---@class Button : Element
local Button = class(Element)

---@param id string
---@param props ButtonProps
function Button:new(id, props) return Class.new(self, id, props) --[[@as Button]] end
---@param id string
---@param props ButtonProps
function Button:init(id, props)
	self.icon = props.icon
	self.active = props.active
	self.tooltip = props.tooltip
	self.badge = props.badge
	-- custom: keep nil = follow the current player colour (changes live from Settings)
	self.foreground = props.foreground
	self.background = props.background
	self.is_clickable = true
	---@type fun()|nil
	self.on_click = props.on_click
	Element.init(self, id, props)
end

-- custom: hovering the Previous/Next episode buttons shows a card above them with a still from
-- that episode/movie and its name (skipintro.lua makes the stills: user-data/ep-prev-info/-next-info)
local PREVIEW_ID = 57
local preview = {owner = nil, key = nil}
local function preview_hide()
	if preview.key then mp.command_native({'overlay-remove', PREVIEW_ID}) end
	preview.owner, preview.key = nil, nil
end
mp.add_periodic_timer(0.1, function()
	local o = preview.owner
	if o and (o.proximity_raw > 0 or o:get_visibility() <= 0) then
		preview_hide()
		request_render()
	end
end)
local function fit_text(t, opts, max_w)
	t = tostring(t or '')
	if text_width(t, opts) <= max_w then return t end
	while #t > 1 and text_width(t .. '…', opts) > max_w do t = t:sub(1, -2) end
	return t:gsub('%s+$', '') .. '…'
end

function Button:render_preview(ass, visibility)
	local which = self.icon == 'keyboard_double_arrow_right' and 'next' or 'prev'
	local info = mp.get_property_native('user-data/ep-' .. which .. '-info')
	if type(info) ~= 'table' or not info.title then return false end
	local k = state.scale
	-- (name only - no picture)
	local dw, dh = round(300 * k), 0
	local pad = round(12 * k)
	local w = dw + pad * 2
	local h = round(78 * k)
	local cx = (self.ax + self.bx) / 2
	local x1 = clamp(round(8 * k), round(cx - w / 2), round(display.width - w - 8 * k))
	local y2 = self.ay - round(12 * k)
	local y1 = y2 - h
	-- see-through dark box with a clear outline in the player colour; text outlined too
	ass:rect(x1, y1, x1 + w, y2, {color = '000000', radius = round(10 * k), border = math.max(1.5, 1.6 * k), border_color = fg,
		opacity = {primary = 0.45 * visibility, border = 0.75 * visibility}})
	local tx, ty = x1 + pad, y1 + round(2 * k)
	local bord = math.max(1.5, options.text_border * k * 1.2)
	local small = {size = round(14 * k * options.font_scale), color = fg, opacity = 0.85 * visibility, border = bord, border_color = '000000'}
	local big = {size = round(19 * k * options.font_scale), color = fg, bold = true, opacity = visibility, border = bord, border_color = '000000'}
	local sub = {size = round(15 * k * options.font_scale), color = fg, opacity = 0.95 * visibility, border = bord, border_color = '000000'}
	local tw = w - pad * 2
	ass:txt(tx, ty + round(18 * k), 4, which == 'next' and 'Next' or 'Previous', small)
	ass:txt(tx, ty + round(40 * k), 4, fit_text(info.title, big, tw), big)
	if info.sub and info.sub ~= '' then ass:txt(tx, ty + round(61 * k), 4, fit_text(info.sub, sub, tw), sub) end
	preview.owner = self
	return true
end

-- the Episode List icon: a card outline with two more peeking out behind it (top + right edges).
-- Drawn as smooth filled shapes at 1/8 pixel precision (crisp at small sizes), each with the
-- usual dark outline.
local function episode_icon(x, y, S, fg, bg, alpha_hex, outline)
    local Q = 8 -- \p4: coordinates in 1/8 pixels
    local function P(n) return math.floor(n * Q + 0.5) end
    local K = 0.5523
    local out = {}
    local function add(...) for _, v in ipairs({ ... }) do out[#out + 1] = v end end
    local function M(px, py) add("m", P(px), P(py)) end
    local function Ln(px, py) add("l", P(px), P(py)) end
    local function B(ax, ay, bx, by, cx, cy) add("b", P(ax), P(ay), P(bx), P(by), P(cx), P(cy)) end
    -- rounded rect contour, clockwise (cw) or counter-clockwise
    local function rrect(x1, y1, x2, y2, r, ccw)
        local k = r * K
        if not ccw then
            M(x1 + r, y1) Ln(x2 - r, y1) B(x2 - r + k, y1, x2, y1 + r - k, x2, y1 + r)
            Ln(x2, y2 - r) B(x2, y2 - r + k, x2 - r + k, y2, x2 - r, y2)
            Ln(x1 + r, y2) B(x1 + r - k, y2, x1, y2 - r + k, x1, y2 - r)
            Ln(x1, y1 + r) B(x1, y1 + r - k, x1 + r - k, y1, x1 + r, y1)
        else
            M(x1 + r, y1) B(x1 + r - k, y1, x1, y1 + r - k, x1, y1 + r)
            Ln(x1, y2 - r) B(x1, y2 - r + k, x1 + r - k, y2, x1 + r, y2)
            Ln(x2 - r, y2) B(x2 - r + k, y2, x2, y2 - r + k, x2, y2 - r)
            Ln(x2, y1 + r) B(x2, y1 + r - k, x2 - r + k, y1, x2 - r, y1)
            Ln(x1 + r, y1)
        end
    end
    -- top edge from xs + corner + right edge down to ye, as a band of thickness t with round ends
    local function band(xs, y1, x2, ye, r, t)
        local h = t / 2
        local ro, ri = r + h, r - h
        M(xs, y1 - h) Ln(x2 - r, y1 - h)
        B(x2 - r + ro * K, y1 - h, x2 + h, y1 + r - ro * K, x2 + h, y1 + r)
        Ln(x2 + h, ye)
        B(x2 + h, ye + h * K * 1.8, x2 - h, ye + h * K * 1.8, x2 - h, ye)
        Ln(x2 - h, y1 + r)
        B(x2 - h, y1 + r - ri * K, x2 - r + ri * K, y1 + h, x2 - r, y1 + h)
        Ln(xs, y1 + h)
        B(xs - h * K * 1.8, y1 + h, xs - h * K * 1.8, y1 - h, xs, y1 - h)
    end
    local t = S * 0.092
    local w, h, r, d = S * 0.6, S * 0.48, S * 0.14, S * 0.12
    local x1 = x - (w + 2 * d) / 2
    local y1 = y - (h + 2 * d) / 2 + 2 * d
    local ev = {}
    local function shape()
        ev[#ev + 1] = string.format("{\\an7\\pos(0,0)\\shad0\\blur0.6\\bord%.2f\\1c&H%s&\\3c&H%s&\\1a&H%s&\\3a&H%s&\\p4}%s",
            outline, fg, bg, alpha_hex, alpha_hex, table.concat(out, " "))
        out = {}
    end
    -- back cards: only their top + right edges show; each starts after the corner of the card in front
    for i = 2, 1, -1 do
        local bx1, by1 = x1 + i * d, y1 - i * d
        band(bx1 + r * 0.9, by1, bx1 + w, by1 + h - d * 0.9, r, t)
        shape()
    end
    -- front card: a ring (outer clockwise, inner the other way = hole)
    local hh = t / 2
    rrect(x1 - hh, y1 - hh, x1 + w + hh, y1 + h + hh, r + hh)
    rrect(x1 + hh, y1 + hh, x1 + w - hh, y1 + h - hh, math.max(1, r - hh), true)
    shape()
    return ev
end

function Button:on_coordinates() self.font_size = round((self.by - self.ay) * 0.7) end
function Button:handle_cursor_click()
	if not self.on_click or not self.is_clickable then return end
	-- We delay the callback to next tick, otherwise we are risking race
	-- conditions as we are in the middle of event dispatching.
	-- For example, handler might add a menu to the end of the element stack, and that
	-- than picks up this click event we are in right now, and instantly closes itself.
	mp.add_timeout(0.01, self.on_click)
end

function Button:render()
	local visibility = self:get_visibility()
	if visibility <= 0 then return end
	cursor:zone('primary_click', self, function() self:handle_cursor_click() end)

	local ass = assdraw.ass_new()
	local is_clickable = self.is_clickable and self.on_click ~= nil
	local is_hover = self.proximity_raw <= 0
	local fgc, bgc = self.foreground or fg, self.background or bg
	local foreground = self.active and bgc or fgc
	local background = self.active and fgc or bgc
	local background_opacity = self.active and 1 or config.opacity.controls

	-- custom: every button has its own dark square; hovering lightens it a bit
	if background_opacity > 0 then
		ass:rect(self.ax, self.ay, self.bx, self.by, {
			color = background, radius = state.radius, opacity = visibility * background_opacity,
		})
	end
	if is_hover and is_clickable and not self.active then
		ass:rect(self.ax, self.ay, self.bx, self.by, {
			color = foreground, radius = state.radius, opacity = visibility * 0.2,
		})
	end

	-- Tooltip on hover (Previous/Next episode: a preview card instead)
	local previewed = false
	if is_hover and (self.icon == 'keyboard_double_arrow_left' or self.icon == 'keyboard_double_arrow_right') then
		previewed = self:render_preview(ass, visibility)
	elseif preview.owner == self then
		preview_hide()
	end
	if is_hover and self.tooltip and not previewed then ass:tooltip(self, self.tooltip) end

	-- Badge
	local icon_clip
	if self.badge then
		local badge_font_size = self.font_size * 0.6
		local badge_opts = {size = badge_font_size, color = background, opacity = visibility}
		local badge_width = text_width(self.badge, badge_opts)
		local width, height = math.ceil(badge_width + (badge_font_size / 7) * 2), math.ceil(badge_font_size * 0.93)
		local bx, by = self.bx - 1, self.by - 1
		ass:rect(bx - width, by - height, bx, by, {
			color = foreground,
			radius = state.radius,
			opacity = visibility,
			border = self.active and 0 or 1,
			border_color = background,
		})
		ass:txt(bx - width / 2, by - height / 2, 5, self.badge, badge_opts)

		local clip_border = math.max(self.font_size / 20, 1)
		local clip_path = assdraw.ass_new()
		clip_path:round_rect_cw(
			math.floor((bx - width) - clip_border), math.floor((by - height) - clip_border), bx, by, 3
		)
		icon_clip = '\\iclip(' .. clip_path.scale .. ', ' .. clip_path.text .. ')'
	end

	-- Icon
	local x, y = round(self.ax + (self.bx - self.ax) / 2), round(self.ay + (self.by - self.ay) / 2)
	-- custom: play/pause glyphs look small next to the others, draw them bigger
	local icon_size = (self.icon == 'pause' or self.icon == 'play_arrow') and self.font_size * 1.3
		or (self.icon == 'crop_free' or self.icon == 'fullscreen_exit') and self.font_size * 1.25
		or (self.icon == 'keyboard_double_arrow_left' or self.icon == 'keyboard_double_arrow_right') and self.font_size * 1.4 or self.font_size
	if self.icon == 'video_library' then
		local ev = episode_icon(x, y, icon_size * 1.05, foreground, background,
			string.format('%02X', round(255 * (1 - visibility))), options.text_border * state.scale)
		for _, e in ipairs(ev) do
			ass:new_event()
			ass:append(e)
		end
		return ass
	end
	if self.icon == 'keyboard_double_arrow_right' or self.icon == 'keyboard_double_arrow_left' then
		-- custom: Next / Previous = a solid soft-cornered triangle and a rounded bar ( >| and |< )
		local S = icon_size * 0.62
		local dir = self.icon == 'keyboard_double_arrow_right' and 1 or -1
		local function X(dx) return x + dir * dx end -- mirrored for Previous
		local r = S * 0.09 -- corner rounding (a border in the same colour rounds every corner)
		local h = S * 0.40 -- half height of the whole glyph
		local tl, tt = X(-0.40 * S + r), X(0.16 * S - r * 1.9)
		local tri = string.format('m %.1f %.1f l %.1f %.1f l %.1f %.1f',
			tl, y - h + r * 1.6, tt, y, tl, y + h - r * 1.6)
		local bw = S * 0.085 -- half width of the bar
		local bx = X(0.34 * S)
		local bar = string.format('m %.1f %.1f l %.1f %.1f', bx, y - h + bw, bx, y + h - bw)
		local alpha = string.format('%02X', round(255 * (1 - visibility)))
		local edge = options.text_border * state.scale
		local function draw(shape, bord, color, filled)
			ass:new_event()
			ass:append(string.format('{\\pos(0,0)\\rDefault\\an7\\blur0\\shad0\\bord%.2f\\1c&H%s&\\1a&H%s&\\3c&H%s&\\3a&H%s&%s\\p1}%s{\\p0}',
				bord, color, filled and alpha or 'FF', color, alpha, icon_clip or '', shape))
		end
		if edge > 0 then -- thin dark edge like the other buttons
			draw(tri, r + edge, background, true)
			draw(bar, bw + edge, background, false)
		end
		draw(tri, r, foreground, true)
		draw(bar, bw, foreground, false)
		return ass
	end
	if self.icon == 'keyboard_double_arrow_left' or self.icon == 'keyboard_double_arrow_right' then
		-- custom: plain < / > (uosc's original chevrons), lines about 15% thicker
		local thick = icon_size * 0.03 -- extra outline in the icon's own colour = thicker strokes
		local name = self.icon == 'keyboard_double_arrow_left' and 'chevron_left' or 'chevron_right'
		ass:icon(x, y, icon_size, name, {
			color = foreground, border = thick + options.text_border * state.scale, border_color = background,
			opacity = visibility, clip = icon_clip,
		})
		ass:icon(x, y, icon_size, name, {
			color = foreground, border = thick, border_color = foreground, opacity = visibility, clip = icon_clip,
		})
		return ass
	end
	ass:icon(x, y, icon_size, self.icon, {
		color = foreground,
		border = self.active and 0 or options.text_border * state.scale,
		border_color = background,
		opacity = visibility,
		clip = icon_clip,
	})

	return ass
end

-- custom: let the top bar draw the same Episode List icon
_G.uosc_episode_icon = episode_icon

return Button
