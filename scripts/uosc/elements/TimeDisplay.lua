-- custom: "6:52 / 4:05:11" time display for the control bar (streams: position on the left, "-0:42" behind live on the right - click it to jump to live)
local Element = require('elements/Element')

---@class TimeDisplay : Element
local TimeDisplay = class(Element)

function TimeDisplay:new(props) return Class.new(self, props) --[[@as TimeDisplay]] end
function TimeDisplay:init(props)
	self.mode = props and props.mode or 'time' -- 'time' (left) or 'behind' (streams, right)
	Element.init(self, 'time_display_' .. self.mode, props)
	if self.mode == 'behind' then -- keep the timer counting while paused too
		self:observe_mp_property('user-data/live-behind', function() if self:get_visibility() > 0 then request_render() end end)
	end
	if self.mode == 'quality' then -- live streams: "1080p60" (what Streamlink is sending)
		for _, prop in ipairs({'video-params/h', 'container-fps', 'estimated-vf-fps'}) do
			self:observe_mp_property(prop, function() request_render() end)
		end
	end
	if self.mode == 'elapsed' then
		-- hovering the time slides out -5 / +5 buttons on both sides of it
		self.expanded, self.progress = false, 0
		self.collapse_timer = mp.add_timeout(0.35, function() self:set_expanded(false) end)
		self.collapse_timer:kill()
		self.anim_timer = mp.add_periodic_timer(1 / 60, function()
			local step = (1 / 60) / 0.16
			self.progress = clamp(0, self.progress + (self.expanded and step or -step), 1)
			request_render()
			if self.progress == (self.expanded and 1 or 0) then self.anim_timer:kill() end
		end)
		self.anim_timer:kill()
	end
end

function TimeDisplay:set_expanded(value)
	if self.expanded == value then return end
	self.expanded = value
	if not self.anim_timer:is_enabled() then self.anim_timer:resume() end
end

function TimeDisplay:on_global_mouse_move()
	if self.mode ~= 'elapsed' then return end
	local inside = cursor.x >= self.ax and cursor.x <= self.bx and cursor.y >= self.ay and cursor.y <= self.by
	if self:get_visibility() > 0 and inside then
		self.collapse_timer:kill()
		self:set_expanded(true)
	elseif self.expanded and not self.collapse_timer:is_enabled() then
		self.collapse_timer:resume()
	end
end
function TimeDisplay:on_global_mouse_leave()
	if self.mode == 'elapsed' then self:set_expanded(false) end
end

local PILL_OPACITY = 0.15 -- darkness of the oval behind the time (0 = none, 1 = solid)

local function fmt(t)
	t = math.max(0, math.floor(t or 0))
	local h, m, s = math.floor(t / 3600), math.floor(t % 3600 / 60), t % 60
	if h > 0 then return string.format('%d:%02d:%02d', h, m, s) end
	return string.format('%d:%02d', m, s)
end

local function is_stream()
	return mp.get_property_native('user-data/live') == true -- live streams only (YouTube videos count as files)
end

function TimeDisplay:on_prop_time()
	if self:get_visibility() > 0 then request_render() end
end

function TimeDisplay:render()
	local visibility = self:get_visibility()
	if visibility <= 0 or not state.time then return end
	local text, live
	if self.mode == 'behind' then -- streams: how far behind live, e.g. "-0:42" (click = jump to live)
		-- estimated by golive.lua from the clock, so it's right even after a long pause
		local behind = mp.get_property_number('user-data/live-behind')
		if not behind then
			if not (state.duration and state.duration > 0) then return end
			behind = state.duration - state.time
		end
		text = '-' .. fmt(behind)
		live = false
	elseif self.mode == 'quality' then
		local h = mp.get_property_number('video-params/h')
		if not h then return end
		local fps = mp.get_property_number('container-fps') or mp.get_property_number('estimated-vf-fps') or 0
		text = string.format('%dp%s', h, fps >= 48 and '60' or '')
		if mp.get_property_native('user-data/autoq') then text = 'Auto · ' .. text end -- (autoquality.lua)
	elseif self.mode == 'elapsed' then -- left of the seek bar: time played
		text = fmt(state.time)
	elseif self.mode == 'total' then -- right of the seek bar: full length, hover = time remaining
		if not (state.duration and state.duration > 0) then return end
		text = self.hovered_total and ('-' .. fmt(state.duration - state.time)) or fmt(state.duration)
	else
		-- streams: count from when you opened it (golive.lua remembers that moment)
		local start = is_stream() and mp.get_property_number('user-data/live-start') or 0
		text = fmt(state.time - (start or 0))
		if state.duration and state.duration > 0 and not is_stream() then
			text = text .. ' / ' .. fmt(state.duration)
		end
	end
	local ass = assdraw.ass_new()
	local height = self.by - self.ay
	local size = round(height * 0.56 * options.font_scale)
	local cx, cy = (self.ax + self.bx) / 2, (self.ay + self.by) / 2
	-- dark oval (pill) around the numbers, sized to the text
	local w = text_width(text, {size = size}) + size * 1.4
	if self.mode == 'total' and state.duration then -- same width for both texts, so nothing jumps on hover
		w = text_width('-' .. fmt(state.duration), {size = size}) + size * 1.4
	end
	local h = height * 0.82
	-- -5 / +5 buttons (elapsed time only): how far they're slid out, 0..1
	local p = self.mode == 'elapsed' and (1 - (1 - (self.progress or 0)) ^ 3) or 0
	local btn, bgap = h, 4 * state.scale
	local extra = (btn + bgap) * 2 * p
	-- custom: make this slot exactly as wide as the pill (no empty space next to it)
	if self.control and height > 0 then
		local want = math.ceil((w + 4) / height * 4) / 4 + extra / height -- rounded so it doesn't jitter every second
		if math.abs(want - self.control.ratio) > 0.01 then
			self.control.ratio = want
			mp.add_timeout(0, function() Elements:maybe('controls', 'update_dimensions') end)
		end
	end
	local hover = cursor.x >= cx - w / 2 and cursor.x <= cx + w / 2 and cursor.y >= cy - h / 2 and cursor.y <= cy + h / 2
	if self.mode == 'total' and hover ~= (self.hovered_total or false) then
		self.hovered_total = hover
		request_render()
	end
	ass:rect(cx - w / 2, cy - h / 2, cx + w / 2, cy + h / 2, {
		color = '000000', radius = h / 2, -- same oval pill as the time
		opacity = ((hover and (self.mode == 'behind' or self.mode == 'quality')) and 0.45 or PILL_OPACITY) * visibility, -- darker on hover = clickable
	})
	if self.mode == 'behind' then -- the timer itself is the "go to live" button
		cursor:zone('primary_click', {ax = cx - w / 2, ay = cy - h / 2, bx = cx + w / 2, by = cy + h / 2}, function()
			mp.command('script-binding golive/go-live')
		end)
		if hover then ass:tooltip({ax = cx - w / 2, ay = self.ay, bx = cx + w / 2, by = self.by}, 'Jump to live') end
	end
	if self.mode == 'quality' then -- custom: click "1080p60" to pick another quality (episodes.lua)
		cursor:zone('primary_click', {ax = cx - w / 2, ay = cy - h / 2, bx = cx + w / 2, by = cy + h / 2}, function()
			mp.command('script-binding episodes/quality')
		end)
		if hover then ass:tooltip({ax = cx - w / 2, ay = self.ay, bx = cx + w / 2, by = self.by}, 'Quality') end
	end
	if p > 0.01 then
		for _, b in ipairs({{-1, 'replay_5', 'golive/back-5', 'Back 5 s'}, {1, 'forward_5', 'golive/forward-5', 'Forward 5 s'}}) do
			-- slide out from behind the time to either side, fading in
			local bx = cx + b[1] * (w / 2 + bgap + btn / 2) * p
			local r = {ax = bx - btn / 2, ay = cy - btn / 2, bx = bx + btn / 2, by = cy + btn / 2}
			local hv = p > 0.9 and cursor.x >= r.ax and cursor.x <= r.bx and cursor.y >= r.ay and cursor.y <= r.by
			-- circle arrow with "5" inside, drawn the same way as the big skip flash (golive.lua)
			local fs = btn * (hv and 0.98 or 0.92) -- (no box behind; a touch bigger on hover)
			local al = string.format('%02X', round(255 - 255 * visibility * p))
			local st = string.format('\\bord%.2f\\shad0\\1c&H%s&\\3c&H%s&\\1a&H%s&\\3a&H%s&', options.text_border * state.scale, fg, bg, al, al)
			ass:new_event()
			ass:append(string.format('{\\rDefault\\an5\\pos(%.1f,%.1f)%s%s\\fnMaterialIconsRound-Regular\\fs%.1f}replay', bx, cy, st, b[1] > 0 and '\\fry180' or '', fs))
			ass:new_event()
			ass:append(string.format('{\\rDefault\\an5\\pos(%.1f,%.1f)%s\\fnVerdana\\b1\\fs%.1f}5', bx, cy + fs * 0.05, st, fs * 0.32))
			if p > 0.9 then
				cursor:zone('primary_click', r, function() mp.command('script-binding ' .. b[3]) end)
				if hv then ass:tooltip({ax = r.ax, ay = self.ay, bx = r.bx, by = self.by}, b[4]) end
			end
		end
	end
	ass:txt(cx, cy, 5, text, {
		size = size,
		color = fg,
		border = options.text_border * state.scale,
		border_color = bg,
		opacity = visibility,
	})
	return ass
end

return TimeDisplay
