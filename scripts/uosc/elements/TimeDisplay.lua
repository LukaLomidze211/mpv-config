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
end

local PILL_OPACITY = 0.15 -- darkness of the oval behind the time (0 = none, 1 = solid)

local function fmt(t)
	t = math.max(0, math.floor(t or 0))
	local h, m, s = math.floor(t / 3600), math.floor(t % 3600 / 60), t % 60
	if h > 0 then return string.format('%d:%02d:%02d', h, m, s) end
	return string.format('%d:%02d', m, s)
end

local function is_stream()
	local path = mp.get_property('path', '')
	return path == '-' or path:match('^%a+://') ~= nil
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
	-- custom: make this slot exactly as wide as the pill (no empty space next to it)
	if self.control and height > 0 then
		local want = math.ceil((w + 4) / height * 4) / 4 -- rounded so it doesn't jitter every second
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
		opacity = ((hover and self.mode == 'behind') and 0.45 or PILL_OPACITY) * visibility, -- darker on hover = clickable
	})
	if self.mode == 'behind' then -- the timer itself is the "go to live" button
		cursor:zone('primary_click', {ax = cx - w / 2, ay = cy - h / 2, bx = cx + w / 2, by = cy + h / 2}, function()
			mp.command('script-binding golive/go-live')
		end)
		if hover then ass:tooltip({ax = cx - w / 2, ay = self.ay, bx = cx + w / 2, by = self.by}, 'Jump to live') end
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
