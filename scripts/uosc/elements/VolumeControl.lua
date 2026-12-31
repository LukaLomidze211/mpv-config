-- custom: speaker button for the control bar. Hovering it pops a vertical volume slider up above
-- the button (short fade + slide, like the hover cards of the other buttons); leaving hides it.
--   click icon = mute, click/drag the slider = set volume, mouse wheel = +/- volume
local Element = require('elements/Element')

---@class VolumeControl : Element
local VolumeControl = class(Element)

local ANIM_TIME = 0.16 -- seconds for the slide in/out

function VolumeControl:new(props) return Class.new(self, props) --[[@as VolumeControl]] end
function VolumeControl:init(props)
	Element.init(self, 'volume_control', props)
	self.pressed = false
	self.expanded = false
	self.progress = 0 -- 0 = just the button, 1 = fully open
	self.track = {ax = 0, ay = 0, bx = 0, by = 0}
	self.collapse_timer = mp.add_timeout(0.4, function() self:set_expanded(false) end)
	self.collapse_timer:kill()
	self.anim_timer = mp.add_periodic_timer(1 / 60, function() self:animate() end)
	self.anim_timer:kill()
end

local function ease(p) return 1 - (1 - p) ^ 3 end

function VolumeControl:apply_width() request_render() end -- the button keeps its size; only the pop-up moves

function VolumeControl:animate()
	local step = (1 / 60) / ANIM_TIME
	self.progress = clamp(0, self.progress + (self.expanded and step or -step), 1)
	self:apply_width()
	if self.progress == (self.expanded and 1 or 0) then self.anim_timer:kill() end
end

function VolumeControl:set_expanded(value)
	if self.expanded == value then return end
	self.expanded = value
	if not self.anim_timer:is_enabled() then self.anim_timer:resume() end
end

function VolumeControl:is_cursor_inside()
	if cursor.x >= self.ax and cursor.x <= self.bx and cursor.y >= self.ay and cursor.y <= self.by then return true end
	local p = self.popup
	return self.progress > 0 and p ~= nil and cursor.x >= p.ax and cursor.x <= p.bx and cursor.y >= p.ay and cursor.y <= self.ay
end

function VolumeControl:set_volume(volume)
	volume = round(volume / options.volume_step) * options.volume_step
	if state.volume == volume then return end
	mp.commandv('set', 'volume', clamp(0, volume, state.volume_max))
end

function VolumeControl:set_from_cursor()
	local t = self.track
	if t.by <= t.ay then return end
	self:set_volume(clamp(0, (t.by - cursor.y) / (t.by - t.ay), 1) * state.volume_max)
end

function VolumeControl:on_global_mouse_move()
	if self.pressed then self:set_from_cursor() end
	if self:get_visibility() > 0 and (self.pressed or self:is_cursor_inside()) then
		self.collapse_timer:kill()
		self:set_expanded(true)
	elseif self.expanded and not self.collapse_timer:is_enabled() then
		self.collapse_timer:resume()
	end
end
function VolumeControl:on_global_mouse_leave()
	if not self.pressed then self:set_expanded(false) end
end
function VolumeControl:on_prop_volume() request_render() end
function VolumeControl:on_prop_mute() request_render() end

function VolumeControl:render()
	local visibility = self:get_visibility()
	if visibility <= 0 or not state.volume then return end
	local ass = assdraw.ass_new()
	local height = self.by - self.ay
	local width = self.bx - self.ax
	local cx, cy = (self.ax + self.bx) / 2, (self.ay + self.by) / 2
	local hover = self:is_cursor_inside() or self.pressed

	-- dark square like the other buttons
	if config.opacity.controls > 0 then
		ass:rect(self.ax, self.ay, self.bx, self.by, {
			color = bg, radius = state.radius, opacity = config.opacity.controls * visibility,
		})
	end
	if hover then
		ass:rect(self.ax, self.ay, self.bx, self.by, {color = fg, radius = state.radius, opacity = 0.2 * visibility})
	end

	-- speaker icon (click = mute)
	cursor:zone('primary_click', self, function() mp.commandv('cycle', 'mute') end)
	cursor:zone('wheel_up', self, function() self:set_volume(state.volume + options.volume_step) end)
	cursor:zone('wheel_down', self, function() self:set_volume(state.volume - options.volume_step) end)
	local icon = 'volume_up'
	if state.mute then icon = 'volume_off'
	elseif state.volume <= 0 then icon = 'volume_mute'
	elseif state.volume <= 60 then icon = 'volume_down' end
	ass:icon(cx, cy, height * 0.8, icon, {
		color = fg, border = options.text_border * state.scale, border_color = bg, opacity = visibility,
	})
	if self.progress <= 0 then self.popup = nil return ass end

	-- pop-up above the button: number on top, vertical line below it
	local e = ease(self.progress)
	local alpha = visibility * e
	local pw = round(width * 1.15)
	local ph = round(height * 4.6)
	local gap = round(6 * state.scale)
	local slide = round((1 - e) * 10 * state.scale) -- rises into place while fading in
	local p = {ax = round(cx - pw / 2), bx = round(cx + pw / 2), ay = self.ay - gap - ph + slide, by = self.ay - gap + slide}
	self.popup = {ax = p.ax, bx = p.bx, ay = p.ay, by = self.ay}
	ass:rect(p.ax, p.ay, p.bx, p.by, {
		color = bg, radius = state.radius * 1.5, opacity = {primary = 0.82 * alpha, border = 0.18 * alpha},
		border = math.max(1, round(state.scale)), border_color = fg,
	})
	local num_size = round(height * 0.42 * options.font_scale)
	local top_pad = round(num_size * 1.45)
	local pad = round(height * 0.35)
	local t = {ax = cx, bx = cx, ay = p.ay + top_pad + pad * 0.6, by = p.by - pad}
	self.track = t
	local zone = {ax = p.ax, ay = p.ay, bx = p.bx, by = p.by}
	cursor:zone('wheel_up', zone, function() self:set_volume(state.volume + options.volume_step) end)
	cursor:zone('wheel_down', zone, function() self:set_volume(state.volume - options.volume_step) end)
	if self.progress >= 1 then
		cursor:zone('primary_down', zone, function()
			self.pressed = true
			self:set_from_cursor()
			cursor:once('primary_up', function() self.pressed = false end)
		end)
	end

	local th = math.max(3, round(4 * state.scale))
	local level = clamp(0, state.volume / state.volume_max, 1)
	local vy = t.by - (t.by - t.ay) * level
	local ol = math.max(1, round(state.scale))
	-- track
	ass:rect(cx - th / 2 - ol, t.ay - ol, cx + th / 2 + ol, t.by + ol, {color = '000000', opacity = 0.7 * alpha, radius = th / 2 + ol})
	ass:rect(cx - th / 2, t.ay, cx + th / 2, t.by, {color = 'FFFFFF', opacity = 0.3 * alpha, radius = th / 2})
	-- filled part: darker shade at the bottom (quiet) to the full colour at the top (loud), soft glow
	if t.by - vy > 1 then
		ass:new_event()
		ass:append(string.format('{\\pos(0,0)\\rDefault\\an7\\bord0\\blur%d\\1c&H%s&}', math.max(2, round(4 * state.scale)), fg))
		ass:opacity(0.35 * alpha)
		ass:draw_start()
		ass:rect_cw(cx - th / 2, vy, cx + th / 2, t.by)
		ass:draw_stop()
		local slices = 16
		local seg = (t.by - vy) / slices
		for i = 0, slices - 1 do
			local m = 0.66 + 0.34 * (i + 1) / slices
			local hex = ''
			for k = 1, 5, 2 do hex = hex .. string.format('%02X', math.floor(tonumber(fg:sub(k, k + 1), 16) * m)) end
			if state.mute then hex = '888888' end
			local y2 = i == 0 and math.ceil(t.by + 2) or math.floor(t.by - seg * i + 0.5)
			local y1 = math.floor(t.by - seg * (i + 1) + 0.5)
			if y2 > y1 then
				ass:rect(cx - th / 2, vy, cx + th / 2, t.by, {
					color = hex, opacity = alpha, radius = th / 2,
					clip = string.format('\\clip(%d,%d,%d,%d)', p.ax, y1, p.bx, y2),
				})
			end
		end
	end
	if state.volume_max > 100 then -- mark at 100
		local y100 = t.by - (t.by - t.ay) * (100 / state.volume_max)
		local boosted = state.volume > 100 and not state.mute
		ass:rect(cx - th * 2, y100 - 1, cx + th * 2, y100 + 1, {
			color = fg, opacity = (boosted and 1 or 0.5) * alpha, border = ol, border_color = '000000',
		})
	end
	-- number on top
	ass:txt(cx, p.ay + top_pad / 2 + pad * 0.3, 5, round(state.volume), {
		size = num_size, color = fg, opacity = alpha, bold = true,
		border = options.text_border * state.scale, border_color = bg,
	})
	-- knob
	ass:circle(cx, vy, math.max(th * 1.6, 5) * (self.pressed and 1.25 or 1), {
		color = state.mute and '888888' or fg, opacity = alpha, border = ol, border_color = '000000',
	})
	return ass
end

return VolumeControl
