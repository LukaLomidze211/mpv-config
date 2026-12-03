-- custom: speaker button for the control bar. Hovering it makes the button stretch to the
-- right and a volume line slides out of it (short animation). Leaving shrinks it back.
--   click icon = mute, click/drag line = set volume, mouse wheel = +/- volume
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

function VolumeControl:apply_width()
	if not self.control then return end
	self.control.ratio = 1 + ((self.expanded_ratio or 5) - 1) * ease(self.progress)
	Elements:maybe('controls', 'update_dimensions')
	request_render()
end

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
	return cursor.x >= self.ax and cursor.x <= self.bx and cursor.y >= self.ay and cursor.y <= self.by
end

function VolumeControl:set_volume(volume)
	volume = round(volume / options.volume_step) * options.volume_step
	if state.volume == volume then return end
	mp.commandv('set', 'volume', clamp(0, volume, state.volume_max))
end

function VolumeControl:set_from_cursor()
	local t = self.track
	if t.bx <= t.ax then return end
	self:set_volume(clamp(0, (cursor.x - t.ax) / (t.bx - t.ax), 1) * state.volume_max)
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
	local cy = (self.ay + self.by) / 2
	local hover = self:is_cursor_inside() or self.pressed

	-- dark square like the other buttons (stretches with the opened line)
	if config.opacity.controls > 0 then
		ass:rect(self.ax, self.ay, self.bx, self.by, {
			color = bg, radius = state.radius, opacity = config.opacity.controls * visibility,
		})
	end
	-- lighter while the mouse is on it
	if hover then
		ass:rect(self.ax, self.ay, self.bx, self.by, {
			color = fg, radius = state.radius, opacity = 0.2 * visibility,
		})
	end


	-- speaker icon (click = mute)
	local icon_rect = {ax = self.ax, ay = self.ay, bx = self.ax + height, by = self.by}
	cursor:zone('primary_click', icon_rect, function() mp.commandv('cycle', 'mute') end)
	cursor:zone('wheel_up', self, function() self:set_volume(state.volume + options.volume_step) end)
	cursor:zone('wheel_down', self, function() self:set_volume(state.volume - options.volume_step) end)
	local icon = 'volume_up'
	if state.mute then icon = 'volume_off'
	elseif state.volume <= 0 then icon = 'volume_mute'
	elseif state.volume <= 60 then icon = 'volume_down' end
	ass:icon(self.ax + height / 2, cy, height * 0.8, icon, {
		color = fg, border = options.text_border * state.scale, border_color = bg, opacity = visibility,
	})
	if self.progress <= 0 then return ass end

	-- volume line: laid out at its full (open) length, revealed as the button stretches
	local full_width = height * (self.expanded_ratio or 5.5)
	local pad = round(height * 0.3)
	local num_size = round(height * 0.5 * options.font_scale) -- same size as the time text
	local num_w = text_width('100%', {size = num_size}) -- fixed slot so the line doesn't jump
	local num_gap = round(height * 0.35) -- space between line and number
	local t = {ax = self.ax + height, ay = self.ay, bx = self.ax + full_width - pad - num_w - num_gap, by = self.by}
	self.track = t
	local clip = string.format('\\clip(%d,%d,%d,%d)', self.ax + height - 2, self.ay, self.bx - pad * 0.5, self.by)
	local alpha = visibility * ease(self.progress)
	if self.progress >= 1 then
		cursor:zone('primary_down', {ax = t.ax - 4, ay = t.ay, bx = t.bx + 4, by = t.by}, function()
			self.pressed = true
			self:set_from_cursor()
			cursor:once('primary_up', function() self.pressed = false end)
		end)
	end

	local th = math.max(2, round(3 * state.scale))
	local level = clamp(0, state.volume / state.volume_max, 1)
	local vx = t.ax + (t.bx - t.ax) * level
	local color = state.mute and '888888' or fg
	local ol = math.max(1, round(state.scale)) -- dark outline, same as the seek line
	ass:rect(t.ax - ol, cy - th / 2 - ol, t.bx + ol, cy + th / 2 + ol, {color = '000000', opacity = 0.7 * alpha, clip = clip})
	ass:rect(t.ax, cy - th / 2, t.bx, cy + th / 2, {color = 'FFFFFF', opacity = 0.35 * alpha, clip = clip})
	-- filled part: soft glow + gradient from soft grey (quiet) to white (loud), like the seek bar
	if vx - t.ax > 1 then
		ass:new_event()
		ass:append(string.format('{\\pos(0,0)\\rDefault\\an7\\bord0\\blur%d\\1c&H%s&%s}',
			math.max(2, round(4 * state.scale)), fg, clip))
		ass:opacity(0.35 * alpha)
		ass:draw_start()
		ass:rect_cw(t.ax, cy - th / 2, vx, cy + th / 2)
		ass:draw_stop()
		local slices = 16
		local seg = (vx - t.ax) / slices
		for i = 0, slices - 1 do
			-- darker shade of the player colour (quiet) to the full colour (loud)
			local m = 0.66 + 0.34 * (i + 1) / slices
			local hex = ''
			for k = 1, 5, 2 do hex = hex .. string.format('%02X', math.floor(tonumber(fg:sub(k, k + 1), 16) * m)) end
			if state.mute then hex = '888888' end
			-- whole-pixel bands that touch exactly (no overlap = no seams)
			local x1 = i == 0 and math.floor(t.ax - 2) or math.floor(t.ax + seg * i + 0.5)
			local x2 = math.floor(t.ax + seg * (i + 1) + 0.5)
			x1 = math.max(x1, math.floor(self.ax + height - 2))
			x2 = math.min(x2, math.ceil(self.bx - pad * 0.5))
			if x2 > x1 then
				ass:rect(t.ax, cy - th / 2, vx, cy + th / 2, {
					color = hex, opacity = alpha, radius = th / 2,
					clip = string.format('\\clip(%d,%d,%d,%d)', x1, math.floor(self.ay), x2, math.ceil(self.by)),
				})
			end
		end
	end
	if state.volume_max > 100 then -- mark at 100
		local x100 = t.ax + (t.bx - t.ax) * (100 / state.volume_max)
		local boosted = state.volume > 100 and not state.mute
		ass:rect(x100 - 1, cy - th * 2, x100 + 1, cy + th * 2, {
			color = fg, opacity = (boosted and 1 or 0.5) * alpha, clip = clip, border = ol, border_color = '000000',
		})
	end
	ass:txt(self.ax + full_width - pad - num_w / 2, cy, 5, round(state.volume) .. '%', {
		size = num_size, color = fg, opacity = alpha, clip = clip,
		border = options.text_border * state.scale, border_color = bg,
	})
	ass:circle(vx, cy, math.max(th * 1.8, 4) * (self.pressed and 1.3 or 1), {
		color = color, opacity = alpha, clip = clip, border = ol, border_color = '000000',
	})
	return ass
end

return VolumeControl
