local Element = require('elements/Element')

--[[ VolumeSlider ]]

---@class VolumeSlider : Element
local VolumeSlider = class(Element)
---@param props? ElementProps
function VolumeSlider:new(props) return Class.new(self, props) --[[@as VolumeSlider]] end
function VolumeSlider:init(props)
	Element.init(self, 'volume_slider', props)
	self.pressed = false
	self.nudge_y = 0 -- vertical position where volume overflows 100
	self.nudge_size = 0
	self.draw_nudge = false
	self.spacing = 0
	self.border_size = 0
	self:update_dimensions()
end

function VolumeSlider:update_dimensions()
	self.border_size = math.max(0, round(options.volume_border * state.scale))
end

function VolumeSlider:get_visibility() return Elements.volume:get_visibility(self) end

function VolumeSlider:set_volume(volume)
	volume = round(volume / options.volume_step) * options.volume_step
	if state.volume == volume then return end
	mp.commandv('set', 'volume', clamp(0, volume, state.volume_max))
end

-- custom (circle): the angle around the centre, clockwise from the top, sets 0-100%
function VolumeSlider:set_from_cursor()
	local cx, cy = (self.ax + self.bx) / 2, (self.ay + self.by) / 2
	local a = math.atan2(cursor.x - cx, -(cursor.y - cy)) -- 0 at the top, clockwise
	if a < 0 then a = a + 2 * math.pi end
	self:set_volume(a / (2 * math.pi) * 100)
end

function VolumeSlider:on_display() self:update_dimensions() end
function VolumeSlider:on_options() self:update_dimensions() end
function VolumeSlider:on_coordinates()
	if type(state.volume_max) ~= 'number' or state.volume_max <= 0 then return end
	local width = self.bx - self.ax
	self.nudge_y = self.by - round((self.by - self.ay) * (100 / state.volume_max))
	self.nudge_size = round(width * 0.18)
	self.draw_nudge = self.ay < self.nudge_y
	self.spacing = round(width * 0.2)
end
function VolumeSlider:on_global_mouse_move()
	if self.pressed then self:set_from_cursor() end
end
function VolumeSlider:handle_wheel_up() self:set_volume(state.volume + options.volume_step) end
function VolumeSlider:handle_wheel_down() self:set_volume(state.volume - options.volume_step) end

function VolumeSlider:render()
	local visibility = self:get_visibility()
	local ax, ay, bx, by = self.ax, self.ay, self.bx, self.by
	local width, height = bx - ax, by - ay
	if width <= 0 or height <= 0 or visibility <= 0 then return end

	cursor:zone('primary_down', self, function()
		self.pressed = true
		self:set_from_cursor()
		cursor:once('primary_up', function() self.pressed = false end)
	end)
	cursor:zone('wheel_down', self, function() self:handle_wheel_down() end)
	cursor:zone('wheel_up', self, function() self:handle_wheel_up() end)

	-- custom look: a ring like the one around the top-right time. It fills clockwise from the
	-- top as the volume goes up to 100%: glowing white for the level, faint for the rest.
	-- Above 100% a second, thinner ring inside fills up to the max. Icon + % in the middle.
	local ass = assdraw.ass_new()
	local s = state.scale
	local cx, cy = (ax + bx) / 2, (ay + by) / 2
	local r = math.min(width, height) / 2 - 6 * s
	local vol = state.volume or 0
	-- the ring glides to the new level instead of jumping (the % shows the real value at once)
	local now = mp.get_time()
	if not self.shown then self.shown = vol end
	local dt = math.min(0.1, now - (self.shown_t or now))
	self.shown_t = now
	self.shown = self.shown + (vol - self.shown) * (1 - math.exp(-dt * 16))
	if math.abs(self.shown - vol) < 0.2 then self.shown = vol else request_render() end
	local shown = self.shown
	local frac = clamp(0, shown / 100, 1)
	local boost = (state.volume_max or 100) > 100 and clamp(0, (shown - 100) / (state.volume_max - 100), 1) or 0
	local function arc_path(rad, f1, f2) -- out and back along the circle: a clean round-ended line
		local pts, n = {}, math.max(2, math.ceil((f2 - f1) * 2 * math.pi * rad / 1.5))
		for i = 0, n do
			local a = (f1 + (f2 - f1) * i / n) * 2 * math.pi
			pts[#pts + 1] = string.format('%d %d', round((cx + rad * math.sin(a)) * 8), round((cy - rad * math.cos(a)) * 8))
		end
		local back = {}
		for i = #pts - 1, 1, -1 do back[#back + 1] = pts[i] end
		return 'm ' .. pts[1] .. ' l ' .. table.concat(pts, ' ', 2) .. ' ' .. table.concat(back, ' ')
	end
	local function line(path, bord, color, alpha, blur)
		ass:new_event()
		ass:append(string.format('{\\pos(0,0)\\rDefault\\an7\\shad0\\bord%.2f\\blur%.1f\\1a&HFF&\\3c&H%s&\\3a&H%s&\\p4}%s{\\p0}',
			bord, blur or 0, color, alpha, path))
	end
	local function A(a) return string.format('%02X', round(255 - (255 - tonumber(a, 16)) * visibility)) end
	local th = 3.2 * s
	local light = 'FFFFFF'
	local accent = fg -- the player colour (white by default) for the level
	local muted = state.mute
	-- whole ring, faint (dark edge so it shows on bright video)
	local full = arc_path(r, 0, 1)
	line(full, th / 2 + 0.9 * s, '000000', A('90'))
	line(full, th / 2 - 0.3 * s, 'FFFFFF', A('A8'))
	-- the level: glow, dark outline, white line
	local function dotted(rad, upto, w)
		local dots, step, f1 = {}, 0.035, 0
		while f1 < upto do
			dots[#dots + 1] = arc_path(rad, f1, math.min(upto, f1 + 0.004))
			f1 = f1 + step
		end
		if #dots == 0 then return end
		local path = table.concat(dots, ' ')
		line(path, w + 1.1 * s, '000000', A('50'))
		line(path, w, accent, A('00'))
	end
	if muted then
		-- muted: the ring stays filled up to the volume it had, in grey (no glow), with a grey
		-- muted speaker in the middle - changing the volume while muted still moves it
		local grey = 'A0A0A0'
		if frac > 0.002 then
			local path = arc_path(r, 0, frac)
			line(path, th / 2 + 1.1 * s, '000000', A('50'))
			line(path, th / 2, grey, A('00'))
		end
		if boost > 0.002 then
			local path = arc_path(r - 7 * s, 0, boost)
			line(path, 1.6 * s + 0.8 * s, '000000', A('60'))
			line(path, 1.6 * s, grey, A('10'))
		end
	elseif frac > 0.002 then
		local path = arc_path(r, 0, frac)
		line(path, th / 2 + 2.5 * s, accent, A('90'), 4 * s)
		line(path, th / 2 + 1.1 * s, '000000', A('50'))
		line(path, th / 2, accent, A('00'))
	end
	-- boost above 100%: thinner ring just inside
	if boost > 0.002 and not muted then
		local rb = r - 7 * s
		local path = arc_path(rb, 0, boost)
		line(path, 1.6 * s + 1.8 * s, accent, A('A0'), 3 * s)
		line(path, 1.6 * s + 0.8 * s, '000000', A('60'))
		line(path, 1.6 * s, accent, A('10'))
	end
	-- icon + % in the middle
	local icon = 'volume_up'
	if state.mute then icon = 'volume_off'
	elseif vol <= 0 then icon = 'volume_mute'
	elseif vol <= 60 then icon = 'volume_down' end
	-- muted: just the icon, bigger, in the middle
	ass:icon(cx, muted and cy or (cy - r * 0.22), r * (muted and 0.85 or 0.62), icon, {
		color = muted and 'A0A0A0' or accent, border = options.text_border * s, border_color = '000000', opacity = visibility,
	})
	if not muted then ass:txt(cx, cy + r * 0.34, 5, round(vol) .. '%', {
		size = round(r * 0.46 * options.font_scale), color = accent, bold = true, opacity = visibility,
		border = options.text_border * s, border_color = '000000',
	}) end
	return ass
end

--[[ Volume ]]

---@class Volume : Element
local Volume = class(Element)

function Volume:new() return Class.new(self) --[[@as Volume]] end
function Volume:init()
	Element.init(self, 'volume', {render_order = 7})
	self.size = 0
	self.mute_ay = 0
	self.slider = VolumeSlider:new({anchor_id = 'volume', render_order = self.render_order + 0.5}) -- custom: draw over the pill
	self:update_dimensions()
	-- custom: the top-right time (golive.lua) shows in the same spot; when it's called, hide this
	self:observe_mp_property('user-data/clock-flash', 'native', function(_, t)
		if not t then return end
		self:tween_stop()
		self._flash_out_timer:kill()
		self.forced_visibility = nil
		request_render()
	end)
end

function Volume:destroy()
	self.slider:destroy()
	Element.destroy(self)
end

function Volume:get_visibility()
	if not state.is_idle and not state.has_audio then return 0 end
	-- custom: don't show on mouse hover, only when volume changes (wheel / arrows flash it)
	if self.slider.pressed or self:is_persistent() then return 1 end
	return self.forced_visibility or 0
end

-- custom: flash even when the mouse is near the slider (it's hidden on hover now)
function Volume:flash()
	if self.enabled and options.flash_duration > 0 then
		mp.set_property_native('user-data/volume-flash', mp.get_time()) -- golive hides the time meanwhile
		self:tween_stop()
		self.forced_visibility = 1
		request_render()
		self._flash_out_timer.timeout = options.flash_duration / 1000
		self._flash_out_timer:kill()
		self._flash_out_timer:resume()
	end
end

function Volume:update_dimensions()
	self.size = round(options.volume_size * state.scale)
	local min_y = Elements:v('top_bar', 'by') or Elements:v('window_border', 'size', 0)
	-- custom: controls are below the timeline now, so stop above whichever is higher
	local max_y = math.min(Elements:v('controls', 'ay', math.huge), Elements:v('timeline', 'ay', math.huge),
		display.height - Elements:v('window_border', 'size', 0))
	local available_height = max_y - min_y
	-- custom: a circle in the top-right corner, in the same spot as the time (golive.lua)
	local k = display.height / 720 -- golive draws the time in 720-high units
	local d = round(self.size * 2.3)
	self.enabled = available_height > d
	self.bx = round(display.width - 24 * k)
	self.ax = self.bx - d
	self.ay = round(9 * k)
	self.by = self.ay + d
	self.mute_ay = self.by
	self.slider.enabled = self.enabled
	self.slider:set_coordinates(self.ax, self.ay, self.bx, self.by) -- custom: one pill, full height
end

function Volume:on_display() self:update_dimensions() end
function Volume:on_prop_border() self:update_dimensions() end
function Volume:on_prop_title_bar() self:update_dimensions() end
function Volume:on_prop_volume_max() self:update_dimensions() end
function Volume:on_controls_reflow() self:update_dimensions() end
function Volume:on_options() self:update_dimensions() end

function Volume:render()
	local visibility = self:get_visibility()
	if visibility <= 0 then return end
	-- Reset volume on secondary click
	cursor:zone('secondary_click', self, function()
		mp.set_property_native('mute', false)
		mp.set_property_native('volume', 100)
	end)
	-- custom: everything is drawn by the slider (one pill); nothing extra here
end

return Volume
