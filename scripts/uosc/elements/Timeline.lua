local Element = require('elements/Element')

---@class Timeline : Element
local Timeline = class(Element)

function Timeline:new() return Class.new(self) --[[@as Timeline]] end
function Timeline:init()
	Element.init(self, 'timeline', {render_order = 5})
	---@type false|{pause: boolean, distance: number, last: {x: number, y: number}}
	self.pressed = false
	self.obstructed = false
	self.size = 0
	self.progress_size = 0
	self.min_progress_size = 0 -- used for `flash-progress`
	self.font_size = 0
	self.top_border = 0
	self.line_width = 0
	self.progress_line_width = 0
	self.is_hovered = false
	self.has_thumbnail = false
	self.heatmap = nil

	self:decide_progress_size()
	self:update_dimensions()

	-- Load Youtube heatmap data if available
	self:register_mp_event('file-loaded', function()
		self.heatmap = load_youtube_heatmap()
	end)
	-- Release any dragging and clear heatmap when file gets unloaded
	self:register_mp_event('end-file', function()
		self.pressed = false
		self.heatmap = nil
	end)
end

function Timeline:get_visibility()
	return math.max(Elements:maybe('controls', 'get_visibility') or 0, Element.get_visibility(self))
end

function Timeline:decide_enabled()
	local previous = self.enabled
	self.enabled = not self.obstructed and state.duration ~= nil and state.duration > 0 and state.time ~= nil
	if self.enabled ~= previous then Elements:trigger('timeline_enabled', self.enabled) end
end

function Timeline:get_effective_size()
	if Elements:v('speed', 'dragging') then return self.size end
	local progress_size = math.max(self.min_progress_size, self.progress_size)
	return progress_size + math.ceil((self.size - self.progress_size) * self:get_visibility())
end

function Timeline:get_is_hovered() return self.enabled and self.is_hovered end

function Timeline:update_dimensions()
	self.size = round(options.timeline_size * state.scale)
	self.top_border = round(options.timeline_border * state.scale)
	self.line_width = round(options.timeline_line_width * state.scale)
	self.progress_line_width = round(options.progress_line_width * state.scale)
	self.font_size = math.floor(math.min((self.size + 60 * state.scale) * 0.2, self.size * 0.96) * options.font_scale)
	local window_border_size = Elements:v('window_border', 'size', 0)
	local c = Elements.controls
	if c and c.enabled and c.space_ax and c.space_bx - c.space_ax > 80 * state.scale then
		-- custom: timeline sits in the same row as the buttons, in the empty middle between them
		local gap = round(12 * state.scale)
		local cy = (c.ay + c.by) / 2
		self.controls_space = 0
		self.ax = round(c.space_ax + gap)
		self.bx = round(c.space_bx - gap)
		self.by = round(cy + self.size / 2)
		self.ay = self.by - self.size - self.top_border
	else
		-- custom: leave room under the timeline for the control buttons
		self.controls_space = (options.controls and options.controls ~= 'never')
			and round((options.controls_size + options.controls_margin * 2) * state.scale) or 0
		self.ax = window_border_size
		self.ay = display.height - window_border_size - self.controls_space - self.size - self.top_border
		self.bx = display.width - window_border_size
		self.by = display.height - window_border_size - self.controls_space
	end
	self.width = self.bx - self.ax
	self.chapter_size = math.max((self.by - self.ay) / 10, 3)
	self.chapter_size_hover = self.chapter_size * 2

	-- Disable if not enough space
	local available_space = display.height - window_border_size * 2 - Elements:v('top_bar', 'size', 0)
	self.obstructed = available_space < self.size + 10
	self:decide_enabled()
end

function Timeline:decide_progress_size()
	local show = options.progress == 'always'
		or (options.progress == 'fullscreen' and state.fullormaxed)
		or (options.progress == 'windowed' and not state.fullormaxed)
	self.progress_size = show and options.progress_size or 0
end

function Timeline:toggle_progress()
	local current = self.progress_size
	self:tween_property('progress_size', current, current > 0 and 0 or options.progress_size)
	request_render()
end

function Timeline:flash_progress()
	if self.enabled and options.flash_duration > 0 then
		if not self._flash_progress_timer then
			self._flash_progress_timer = mp.add_timeout(options.flash_duration / 1000, function()
				self:tween_property('min_progress_size', options.progress_size, 0)
			end)
			self._flash_progress_timer:kill()
		end

		self:tween_stop()
		self.min_progress_size = options.progress_size
		request_render()
		self._flash_progress_timer.timeout = options.flash_duration / 1000
		self._flash_progress_timer:kill()
		self._flash_progress_timer:resume()
	end
end

-- custom: live streams whose clock started when the streamer went live (e.g. 5:27:13): the bar starts
-- at the moment you opened the stream instead of showing the whole broadcast (golive.lua: user-data/live-start)
local live_shift = 0 -- > 0 while render() works on shifted times
local function live_base()
	if mp.get_property_native('user-data/live') ~= true then return 0 end
	local b = mp.get_property_number('user-data/live-start') or 0
	if not state.duration or b <= 0 or b >= state.duration - 1 then return 0 end
	return b
end

function Timeline:get_time_at_x(x)
	local outside = live_shift == 0 and live_base() or 0
	if outside > 0 then
		state.time, state.duration = state.time - outside, state.duration - outside
		local ok, t = pcall(self.get_time_at_x_inner, self, x)
		state.time, state.duration = state.time + outside, state.duration + outside
		return ok and (t + outside) or state.time
	end
	return self:get_time_at_x_inner(x)
end
function Timeline:get_time_at_x_inner(x)
	local line_width = (options.timeline_style == 'line' and self.line_width - 1 or 0)
	local time_width = self.width - line_width - 1
	local fax = (time_width) * state.time / state.duration
	local fbx = fax + line_width
	-- time starts 0.5 pixels in
	x = x - self.ax - 0.5
	if x > fbx then
		x = x - line_width
	elseif x > fax then
		x = fax
	end
	local progress = clamp(0, x / time_width, 1)
	return state.duration * progress
end

---@param fast? boolean
function Timeline:set_from_cursor(fast)
	if state.time and state.duration then
		mp.commandv('seek', self:get_time_at_x(cursor.x), fast and 'absolute+keyframes' or 'absolute+exact')
	end
end

function Timeline:clear_thumbnail()
	if self.has_thumbnail then
		mp.commandv('script-message-to', 'thumbfast', 'clear')
		self.has_thumbnail = false
	end
end

function Timeline:handle_cursor_down()
	self.pressed = {pause = state.pause, distance = 0, last = {x = cursor.x, y = cursor.y}}
	mp.set_property_native('pause', true)
	self:set_from_cursor()
end
function Timeline:on_prop_duration() self:decide_enabled() end
function Timeline:on_prop_time() self:decide_enabled() end
function Timeline:on_prop_border() self:update_dimensions() end
function Timeline:on_prop_title_bar() self:update_dimensions() end
function Timeline:on_prop_fullormaxed()
	self:decide_progress_size()
	self:update_dimensions()
end
function Timeline:on_display() self:update_dimensions() end
function Timeline:on_options()
	self:decide_progress_size()
	self:update_dimensions()
end
function Timeline:handle_cursor_up()
	if self.pressed then
		mp.set_property_native('pause', self.pressed.pause)
		self.pressed = false
	end
end
function Timeline:on_global_mouse_leave()
	self.pressed = false
end

function Timeline:on_global_mouse_move()
	if self.pressed then
		self.pressed.distance = self.pressed.distance + get_point_to_point_proximity(self.pressed.last, cursor)
		self.pressed.last.x, self.pressed.last.y = cursor.x, cursor.y
		if state.is_video and math.abs(cursor:get_velocity().x) / self.width * state.duration > 30 then
			self:set_from_cursor(true)
		else
			self:set_from_cursor()
		end
	end
end

function Timeline:cursor_command(command)
	if type(command) == 'string' and #command > 0 and state.time and state.duration then
		local expanded_command = command:gsub("{time}", self:get_time_at_x(cursor.x))
		mp.command(expanded_command)
	end
end

function Timeline:render()
	local b = (state.time and state.duration) and live_base() or 0
	if b == 0 then return self:render_inner() end
	local t, d, u = state.time, state.duration, state.uncached_ranges
	state.time, state.duration = t - b, d - b
	if u then
		local shifted = {}
		for _, r in ipairs(u) do
			if r[2] > b then shifted[#shifted + 1] = {math.max(0, r[1] - b), r[2] - b} end
		end
		state.uncached_ranges = shifted
	end
	live_shift = b
	local ok, res = pcall(self.render_inner, self)
	live_shift = 0
	state.time, state.duration, state.uncached_ranges = t, d, u
	if not ok then error(res) end
	return res
end
function Timeline:render_inner()
	if self.size == 0 then
		self:clear_thumbnail()
		return
	end

	local size = self:get_effective_size()
	local visibility = self:get_visibility()
	self.is_hovered = false

	if size < 1 then
		self:clear_thumbnail()
		return
	end

	if self.proximity_raw <= 0 then
		self.is_hovered = true
	end
	if visibility > 0 then
		cursor:zone('primary_down', self, function()
			self:handle_cursor_down()
			cursor:once('primary_up', function() self:handle_cursor_up() end)
		end)
		if #options.timeline_mbtn_right > 0 then
			cursor:zone('secondary_down', self, function()
				self:cursor_command(options.timeline_mbtn_right)
			end)
		end
		if config.timeline_step ~= 0 then
			cursor:zone('wheel_down', self, function()
				mp.commandv('seek', -config.timeline_step, config.timeline_step_flag)
			end)
			cursor:zone('wheel_up', self, function()
				mp.commandv('seek', config.timeline_step, config.timeline_step_flag)
			end)
		end
	end

	local ass = assdraw.ass_new()
	local progress_size = math.max(self.min_progress_size, self.progress_size)

	-- Text opacity rapidly drops to 0 just before it starts overflowing, or before it reaches progress_size
	local hide_text_below = math.max(self.font_size * 0.8, progress_size * 2)
	local hide_text_ramp = hide_text_below / 2
	local text_opacity = clamp(0, size - hide_text_below, hide_text_ramp) / hide_text_ramp

	local tooltip_gap = round(2 * state.scale)
	local timestamp_gap = tooltip_gap

	local spacing = math.max(math.floor((self.size - self.font_size) / 2.5), 4)
	local progress = state.time / state.duration
	local is_line = options.timeline_style == 'line'
	-- custom: on live streams the bar is almost always full, so use the thin line there instead of the pill
	local is_live = mp.get_property_native('user-data/live') == true -- (YouTube videos get the normal bar)
	-- custom: Twitch VODs get the same see-through band as live streams
	local is_band = is_live or (state.path or ''):match('twitch%.tv/videos/') ~= nil
	local is_pill = options.timeline_style == 'pill' and not is_band -- custom: thicker rounded bar, no dot
	local is_dot = options.timeline_style == 'dot' or options.timeline_style == 'pill' -- custom: thin line + dot (pill builds on it)
	DOT_COLOR = fg -- custom: the player colour (Settings > Player > colour), white by default

	-- Foreground & Background bar coordinates
	local bax, bay, bbx, bby = self.ax, self.by - size - self.top_border, self.bx, self.by
	local fax, fay, fbx, fby = 0, bay + self.top_border, 0, bby
	local fcy = fay + (size / 2)

	local line_width = 0

	if is_line then
		local minimized_fraction = 1 - math.min((size - progress_size) / ((self.size - progress_size) / 8), 1)
		local progress_delta = progress_size > 0 and self.progress_line_width - self.line_width or 0
		line_width = self.line_width + (progress_delta * minimized_fraction)
		fax = bax + (self.width - line_width) * progress
		fbx = fax + line_width
		line_width = line_width - 1
	else
		fax, fbx = bax, bax + self.width * progress
	end

	-- custom 'dot' style: progress is a thin line along the top of the bar
	local track_h = 0
	if is_dot then
		track_h = is_band and math.max(10, round(16 * state.scale)) -- streams + Twitch VODs: a bit thicker band
			or is_pill and math.max(7, round(11 * state.scale)) or math.max(2, round(3 * state.scale))
		-- line centered in the timeline's box
		local mid = (self.ay + self.top_border + self.by) / 2
		fay = math.max(round(mid - track_h / 2), bay)
		fby = math.min(fay + track_h, bby)
	end

	local foreground_size = fby - fay
	local foreground_coordinates = round(fax) .. ',' .. fay .. ',' .. round(fbx) .. ',' .. fby -- for clipping

	-- time starts 0.5 pixels in
	local time_ax = bax + 0.5
	local time_width = self.width - line_width - 1

	-- time to x: calculates x coordinate so that it never lies inside of the line
	local function t2x(time)
		local x = time_ax + time_width * time / state.duration
		return time <= state.time and x or x + line_width
	end

	-- Background
	ass:new_event()
	ass:pos(0, 0)
	ass:append('{\\rDefault\\an7\\blur0\\bord0\\1c&H' .. bg .. '}')
	ass:opacity(is_dot and 0 or config.opacity.timeline) -- custom: no dark strip behind the dot-style line
	ass:draw_start()
	if is_dot then
		ass:rect_cw(bax, bay, bbx, bby)
	else
		ass:rect_cw(bax, bay, fax, bby) --left of progress
		ass:rect_cw(fbx, bay, bbx, bby) --right of progress
		ass:rect_cw(fax, bay, fbx, fay) --above progress
	end
	ass:draw_stop()

	-- custom: same dark background continues behind the buttons below the timeline
	if not is_dot and self.controls_space > 0 and visibility > 0 and Elements:v('controls', 'enabled') then
		ass:rect(bax, bby, bbx, bby + self.controls_space, {
			color = bg, opacity = (is_dot and 0.6 or config.opacity.timeline) * visibility,
		})
	end

	-- Progress
	local function draw_progress()
		if is_pill then
			-- rounded pill: see-through dark inside, thin outline, buffered part light grey, watched part white
			local ol = math.max(1, round(state.scale))
			local pr = (fby - fay) / 2
			ass:rect(bax, fay, bbx, fby, {
				color = '2e2e2e', radius = pr, border = ol, border_color = '000000',
				opacity = {primary = 0.35, border = 0.8},
			})
			local function fill_to(x_from, x_to, color, opacity)
				if x_to - x_from < 0.5 then return end
				ass:rect(bax, fay, bbx, fby, {
					color = color, radius = pr, opacity = opacity,
					clip = string.format('\\clip(%d,%d,%d,%d)', math.floor(x_from), math.floor(fay - 2), math.ceil(x_to), math.ceil(fby + 2)),
				})
			end
			-- buffered (already downloaded ahead of you) - live streams only (YouTube videos look like files)
			local live = mp.get_property_native('user-data/live') == true
			if live and state.cache_duration and state.cache_duration > 0 and state.duration and state.duration > 0 then
				local bx_buf = math.min(bbx, t2x(math.min(state.time + state.cache_duration, state.duration)))
				fill_to(fbx, bx_buf, 'ffffff', 0.4)
			end
			-- soft glow under the watched part
			if fbx - bax > 1 then
				ass:new_event()
				ass:append(string.format('{\\pos(0,0)\\rDefault\\an7\\bord0\\blur%d\\1c&H%s&}', math.max(2, round(4 * state.scale)), fg))
				ass:opacity(0.35)
				ass:draw_start()
				ass:rect_cw(bax, fay, fbx, fby)
				ass:draw_stop()
			end
			-- watched part: gradient from soft grey (start) to white (where you are now)
			local slices = 24
			local seg = (fbx - bax) / slices
			for i = 0, slices - 1 do
				local f = (i + 1) / slices
				local m = 0.66 + 0.34 * f -- from a darker shade of the player colour to the full colour
				local hex = ''
				for k = 1, 5, 2 do hex = hex .. string.format('%02X', math.floor(tonumber(fg:sub(k, k + 1), 16) * m)) end
				fill_to(bax - 2 + (i == 0 and 0 or 2) + seg * i, bax + seg * (i + 1) + 0.5, hex, 1)
			end
		elseif is_dot and is_band then
			-- custom: streams = classic uosc 'line' look: see-through dark band, white line where you are
			local r = (fby - fay) / 2 -- fully rounded ends
			-- position marker: thick, taller than the band, dark outline so it pops on any video
			local lw = math.max(4, round(4 * state.scale))
			local ext = math.max(4, round(5 * state.scale))
			local ol = math.max(1, round(1.5 * state.scale))
			local lx = clamp(bax + r + 2, fbx - lw / 2, bbx - r - 2 - lw) -- stays clear of the rounded ends
			ass:rect(bax, fay, bbx, fby, {
				color = bg, opacity = {primary = 0.45, border = 0.4}, radius = r,
				border = math.max(1, round(state.scale)), border_color = 'ffffff',
			}) -- faint light edge so the rounded shape shows on dark video
			ass:rect(lx, fay - ext, lx + lw, fby + ext, { -- sticks out evenly above and below the band
				color = fg, opacity = 1, radius = lw / 2, border = ol, border_color = '000000',
			})
		elseif is_dot then
			local ol = math.max(1, round(state.scale)) -- dark outline so it stays visible on bright video
			ass:rect(bax - ol, fay - ol, bbx + ol, fby + ol, {color = '000000', opacity = 0.7})
			ass:rect(bax, fay, bbx, fby, {opacity = 0.35}) -- track
			ass:rect(bax, fay, fbx, fby, {color = DOT_COLOR, opacity = is_live and 0.55 or 1}) -- watched part (fainter on streams)
		else
			ass:rect(fax, fay, fbx, fby, {opacity = config.opacity.position})
		end
	end

	-- Youtube heatmap
	local function draw_heatmap()
		if options.timeline_heatmap ~= 'no' and self.heatmap and config.opacity.heatmap > 0 and visibility > 0 then
			local is_above = options.timeline_heatmap == 'above'
			local height = math.min(40, size / self.size * 40)
			local ax, ay = bax, is_above and (bay - height) or (bay + self.top_border)
			local bx, by = bbx, is_above and bay or bby
			local opts = {color = config.color.heatmap, opacity = config.opacity.heatmap * visibility}
			local clip_ay = is_above and (ay - 10) or ay
			opts.clip = string.format('\\clip(%d,%d,%d,%d)', ax, clip_ay, bx, by)
			ass:smooth_curve(ax, ay, bx, by, self.heatmap, opts)
		end
	end

	-- Change draw order based on 'timeline_style' to keep the heatmap visible
	if is_line then
		draw_heatmap()
		draw_progress()
	else
		draw_progress()
		draw_heatmap()
	end

	-- Uncached ranges
	if state.uncached_ranges then
		local opts = {size = 80, anchor_y = fby}
		local texture_char = visibility > 0 and 'b' or 'a'
		local offset = opts.size / (visibility > 0 and 24 or 28)
		for _, range in ipairs(state.uncached_ranges) do
			if options.timeline_cache then
				local ax = range[1] < 0.5 and bax or math.floor(t2x(range[1]))
				local bx = range[2] > state.duration - 0.5 and bbx or math.ceil(t2x(range[2]))
				-- custom: solid dark shade instead of stripes (streams: the part you can't rewind to)
				ass:rect(ax, is_dot and fay - 1 or bay, bx, is_dot and fby + 1 or bby, {color = '000000', opacity = 0.55})
			end
			if false then
				opts.color, opts.opacity, opts.anchor_x = 'ffffff', 0.4 - (0.2 * visibility), bax
				ass:texture(ax, fay, bx, fby, texture_char, opts)
				opts.color, opts.opacity, opts.anchor_x = '000000', 0.6 - (0.2 * visibility), bax + offset
				ass:texture(ax, fay, bx, fby, texture_char, opts)
			end
		end
	end

	-- Custom ranges
	for _, chapter_range in ipairs(state.chapter_ranges) do
		local rax = chapter_range.start < 0.1 and bax or t2x(chapter_range.start)
		local rbx = chapter_range['end'] > state.duration - 0.1 and bbx
			or t2x(math.min(chapter_range['end'], state.duration))
		-- custom: openings/endings must stand out from the seek bar: their usual blue while the player
		-- colour is white, white when a colour is chosen (so blue on blue can't happen)
		local rc, ro = chapter_range.color, chapter_range.opacity
		if fg:upper() ~= 'FFFFFF' and rc:upper() == 'F9AB30' then rc, ro = 'FFFFFF', math.max(ro, 0.5) end
		ass:rect(rax, fay, rbx, fby, {color = rc, opacity = ro})
	end

	-- custom: SponsorBlock parts (YouTube) in their usual colours (sponsorblock.lua -> user-data/sponsorblock)
	local sb = state.duration and state.duration > 0 and mp.get_property_native('user-data/sponsorblock')
	if type(sb) == 'table' and #sb > 0 then
		local SB_COLORS = { -- BBGGRR
			sponsor = '00D400', selfpromo = '00FFFF', interaction = 'FF00CC', intro = 'FFFF00',
			outro = 'ED0202', music_offtopic = '0099FF',
		}
		for _, seg in ipairs(sb) do
			local rax = t2x(math.max(0, seg.a))
			local rbx = t2x(math.min(seg.b, state.duration))
			if rbx - rax >= 1 then
				ass:rect(rax, fay, rbx, fby, {color = SB_COLORS[seg.cat] or '00D400', opacity = 0.9})
			end
		end
	end

	-- custom 'dot' style: round handle at the current position
	if is_dot and not is_pill and not is_band and visibility > 0 then
		local r = math.max(track_h * 1.6, 5)
		ass:circle(fbx, (fay + fby) / 2, r, {
			color = DOT_COLOR, opacity = visibility, border = math.max(1, round(state.scale)), border_color = '000000',
		})
	end

	-- Chapters
	local hovered_chapter = nil
	local chapter_cy = is_dot and (fay + fby) / 2 or fay - 1 -- custom: markers centered on the thin line
	if (config.opacity.chapters > 0 and (#state.chapters > 0 or state.ab_loop_a or state.ab_loop_b)) then
		local diamond_radius = is_dot and round(5 * state.scale) -- custom: bigger chapter markers
			or math.min(math.max(1, foreground_size * 0.8), self.chapter_size)
		-- custom: lots of chapters (YouTube videos, soundtracks): small markers so they don't crowd the bar
		if is_dot and #state.chapters > 12 then diamond_radius = math.max(3, round(4 * state.scale)) end
		local diamond_radius_hovered = diamond_radius * 2
		local diamond_border = options.timeline_border and math.max(options.timeline_border, 1) or 1
		if #state.chapters > 12 then diamond_border = math.min(diamond_border, 1) end

		if diamond_radius > 0 then
			-- custom: lots of chapters (YouTube) = thin cuts across the bar instead of diamonds
			local ticks = is_dot and (#state.chapters > 12 or (state.is_stream and not is_live)) -- (all YouTube videos)
			local function draw_chapter(time, radius, opacity)
				local chapter_x, chapter_y = t2x(time), chapter_cy
				if ticks then
					local w = math.max(2, round(2 * state.scale))
					local hh = (fby - fay) / 2 + (radius > diamond_radius and round(3 * state.scale) or 0)
					ass:rect(chapter_x - w / 2, chapter_y - hh, chapter_x + w / 2, chapter_y + hh,
						{color = radius > diamond_radius and fg or '000000', opacity = radius > diamond_radius and 1 or 0.85})
					return
				end
				ass:new_event()
				ass:append(string.format(
					'{\\pos(0,0)\\rDefault\\an7\\blur0\\yshad0.01\\bord%f\\1c&H%s\\3c&H%s\\4c&H%s\\1a&H%X&\\3a&H00&\\4a&H00&}',
					diamond_border, fg, bg, bg, opacity_to_alpha(opacity or config.opacity.chapters)
				))
				ass:draw_start()
				ass:move_to(chapter_x - radius, chapter_y)
				ass:line_to(chapter_x, chapter_y - radius)
				ass:line_to(chapter_x + radius, chapter_y)
				ass:line_to(chapter_x, chapter_y + radius)
				ass:draw_stop()
			end

			if #state.chapters > 0 then
				-- Find hovered chapter indicator
				local closest_delta = math.huge

				if self.proximity_raw < diamond_radius_hovered then
					for i, chapter in ipairs(state.chapters) do
						local chapter_x, chapter_y = t2x(chapter.time), chapter_cy
						local cursor_chapter_delta = math.sqrt((cursor.x - chapter_x) ^ 2 + (cursor.y - chapter_y) ^ 2)
						if cursor_chapter_delta <= diamond_radius_hovered and cursor_chapter_delta < closest_delta then
							hovered_chapter, closest_delta = chapter, cursor_chapter_delta
							self.is_hovered = true
						end
					end
				end

				-- custom: the marker the bar is touching gets big + glows (from when the bar reaches it until the
				-- bar has fully passed it, or at least 1.5 s around it); passed ones bright, upcoming dimmer
				local active_chapter = nil
				local reach = diamond_radius * 1.6 + 1
				for _, chapter in ipairs(state.chapters) do
					local cx = t2x(chapter.time)
					if state.time and ((fbx >= cx - reach and fbx <= cx + reach) or math.abs(state.time - chapter.time) <= 1.5) then
						active_chapter = chapter
					end
				end
				for i, chapter in ipairs(state.chapters) do
					local passed = state.time and chapter.time <= state.time
					if chapter ~= hovered_chapter and (chapter ~= active_chapter or ticks) then
						draw_chapter(chapter.time, diamond_radius, passed and 1 or 0.6)
					end
					local circle = {point = {x = t2x(chapter.time), y = chapter_cy}, r = diamond_radius_hovered}
					if visibility > 0 and chapter == hovered_chapter then
						cursor:zone('primary_down', circle, function()
							mp.commandv('seek', chapter.time, 'absolute+exact')
						end)
					end
				end

				-- active (current position) marker: soft glow + bigger, drawn above the line and dot
				if active_chapter and active_chapter ~= hovered_chapter and not ticks then
					local x = t2x(active_chapter.time)
					local gr = diamond_radius * 1.9
					ass:new_event()
					ass:append(string.format('{\\pos(0,0)\\rDefault\\an7\\bord0\\blur%d\\1c&HFFFFFF&}', math.max(3, round(5 * state.scale))))
					ass:opacity(0.6)
					ass:draw_start()
					ass:move_to(x - gr, chapter_cy)
					ass:line_to(x, chapter_cy - gr)
					ass:line_to(x + gr, chapter_cy)
					ass:line_to(x, chapter_cy + gr)
					ass:draw_stop()
					draw_chapter(active_chapter.time, diamond_radius * 1.6, 1)
				end

				-- Render hovered chapter above others
				if hovered_chapter then
					draw_chapter(hovered_chapter.time, diamond_radius_hovered)
					timestamp_gap = tooltip_gap + round(diamond_radius_hovered)
				else
					timestamp_gap = tooltip_gap + round(diamond_radius)
				end
			end

			-- A-B loop indicators
			local has_a, has_b = state.ab_loop_a and state.ab_loop_a >= 0, state.ab_loop_b and state.ab_loop_b > 0
			local ab_radius = round(math.min(math.max(8, foreground_size * 0.25), foreground_size))

			---@param time number
			---@param kind 'a'|'b'
			local function draw_ab_indicator(time, kind)
				local x = t2x(time)
				ass:new_event()
				ass:append(string.format(
					'{\\pos(0,0)\\rDefault\\an7\\blur0\\yshad0.01\\bord%f\\1c&H%s\\3c&H%s\\4c&H%s\\1a&H%X&\\3a&H00&\\4a&H00&}',
					diamond_border, fg, bg, bg, opacity_to_alpha(config.opacity.chapters)
				))
				ass:draw_start()
				ass:move_to(x, fby - ab_radius)
				if kind == 'b' then ass:line_to(x + 3, fby - ab_radius) end
				ass:line_to(x + (kind == 'a' and 0 or ab_radius), fby)
				ass:line_to(x - (kind == 'b' and 0 or ab_radius), fby)
				if kind == 'a' then ass:line_to(x - 3, fby - ab_radius) end
				ass:draw_stop()
			end

			if has_a then draw_ab_indicator(state.ab_loop_a, 'a') end
			if has_b then draw_ab_indicator(state.ab_loop_b, 'b') end
		end
	end

	local function draw_timeline_timestamp(x, y, align, timestamp, opts)
		opts.color, opts.border_color = fgt, fg
		opts.clip = '\\clip(' .. foreground_coordinates .. ')'
		local func = options.time_precision > 0 and ass.timestamp or ass.txt
		func(ass, x, y, align, timestamp, opts)
		opts.color, opts.border_color = bgt, bg
		opts.clip = '\\iclip(' .. foreground_coordinates .. ')'
		func(ass, x, y, align, timestamp, opts)
	end

	-- Time values
	if text_opacity > 0 then
		local time_opts = {size = self.font_size, opacity = text_opacity, border = options.text_border * state.scale}
		-- Upcoming cache time
		local cache_duration = state.cache_duration and state.cache_duration / state.speed or nil
		if cache_duration and not is_dot and options.buffered_time_threshold > 0
			and cache_duration < options.buffered_time_threshold then
			local margin = 5 * state.scale
			local x, align = fbx + margin, 4
			local cache_opts = {
				size = self.font_size * 0.8, opacity = text_opacity * 0.6, border = options.text_border * state.scale,
			}
			local human = round(cache_duration) .. 's'
			local width = text_width(human, cache_opts)
			local time_width = timestamp_width(state.time_human, time_opts)
			local time_width_end = timestamp_width(state.destination_time_human, time_opts)
			local min_x, max_x = bax + spacing + margin + time_width, bbx - spacing - margin - time_width_end
			if x < min_x then x = min_x elseif x + width > max_x then x, align = max_x, 6 end
			draw_timeline_timestamp(x, fcy, align, human, cache_opts)
		end

		-- Elapsed time
		if state.time_human and not is_dot then -- custom: dot style shows time in the control bar instead
			draw_timeline_timestamp(bax + spacing, fcy, 4, state.time_human, time_opts)
		end

		-- End time
		if state.destination_time_human and not is_dot then
			draw_timeline_timestamp(bbx - spacing, fcy, 6, state.destination_time_human, time_opts)
		end
	end

	-- Hovered time and chapter
	local rendered_thumbnail = false
	-- custom: no seek preview while the mouse is on the volume pop-up (it sits over the timeline)
	local over_volume = Elements.volume_control and (Elements.volume_control.progress or 0) > 0 and Elements.volume_control:is_cursor_inside()
	if (self.proximity_raw <= 0 or self.pressed or hovered_chapter) and not Elements:v('speed', 'dragging') and not over_volume then
		local cursor_x = hovered_chapter and t2x(hovered_chapter.time) or cursor.x
		local hovered_seconds = hovered_chapter and hovered_chapter.time or self:get_time_at_x(cursor.x)

		-- Cursor line
		-- 0.5 to switch when the pixel is half filled in
		local color = ((fax - 0.5) < cursor_x and cursor_x < (fbx + 0.5)) and bg or fg
		local ax, ay, bx, by = cursor_x - 0.5, fay, cursor_x + 0.5, fby
		ass:rect(ax, ay, bx, by, {color = color, opacity = 0.33})
		local tooltip_anchor = {ax = ax, ay = ay - self.top_border, bx = bx, by = by}

		-- Timestamp
		local opts = {
			size = self.font_size, offset = timestamp_gap, margin = tooltip_gap, timestamp = options.time_precision > 0,
		}
		local hovered_time_human = format_time(hovered_seconds, state.duration)
		opts.width_overwrite = timestamp_width(hovered_time_human, opts)
		tooltip_anchor = ass:tooltip(tooltip_anchor, hovered_time_human, opts)

		-- Thumbnail
		if not thumbnail.disabled
			and (not self.pressed or self.pressed.distance < 5)
			and thumbnail.width ~= 0
			and thumbnail.height ~= 0
		then
			local border = math.ceil(math.max(2, state.radius / 2) * state.scale)
			local thumb_x_margin, thumb_y_margin = border + tooltip_gap + bax, border + tooltip_gap
			local thumb_width, thumb_height = thumbnail.width, thumbnail.height
			local thumb_x = round(clamp(
				thumb_x_margin,
				cursor_x - thumb_width / 2,
				display.width - thumb_width - thumb_x_margin
			))
			local thumb_y = round(tooltip_anchor.ay - thumb_y_margin - thumb_height)
			local ax, ay = (thumb_x - border), (thumb_y - border)
			local bx, by = (thumb_x + thumb_width + border), (thumb_y + thumb_height + border)
			ass:rect(ax, ay, bx, by, {
				color = bg,
				border = 1,
				opacity = {main = config.opacity.thumbnail, border = 0.08 * config.opacity.thumbnail},
				border_color = fg,
				radius = state.radius,
			})
			local thumb_seconds = (state.rebase_start_time == false and state.start_time) and
				(hovered_seconds - state.start_time) or hovered_seconds
			mp.commandv('script-message-to', 'thumbfast', 'thumb', thumb_seconds + live_shift, thumb_x, thumb_y)
			self.has_thumbnail, rendered_thumbnail = true, true
			tooltip_anchor.ay = ay
		end

		-- Chapter title
		if config.opacity.chapters > 0 and #state.chapters > 0 then
			local _, chapter = itable_find(state.chapters, function(c) return hovered_seconds >= c.time end,
				#state.chapters, 1)
			if chapter and not chapter.is_end_only then
				ass:tooltip(tooltip_anchor, chapter.title_wrapped, {
					size = self.font_size,
					offset = tooltip_gap,
					responsive = false,
					bold = true,
					width_overwrite = chapter.title_wrapped_width * self.font_size,
					lines = chapter.title_lines,
					margin = tooltip_gap,
				})
			end
		end
	end

	-- Clear thumbnail
	if not rendered_thumbnail then self:clear_thumbnail() end

	return ass
end

return Timeline
