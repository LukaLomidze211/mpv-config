local Element = require('elements/Element')

---@alias TopBarButtonProps {icon: string; hover_fg?: string; hover_bg?: string; command: (fun():string)}

---@class TopBar : Element
local TopBar = class(Element)

function TopBar:new() return Class.new(self) --[[@as TopBar]] end
function TopBar:init()
	Element.init(self, 'top_bar', {render_order = 4})
	self.size = 0
	self.alt_title_size = 0
	self.chapter_size = 0
	self.titles_spacing = 1
	self.icon_size, self.font_size, self.title_by = 1, 1, 1
	self.show_alt_as_main = false
	self.main_title, self.alt_title = nil, nil
	---@type table<string, string|nil>
	self.render_titles = {}
	---@type {index: number; title: string}|nil
	self.current_chapter = nil

	local function maximized_command()
		if state.platform == 'windows' then
			mp.command(state.border
				and (state.fullscreen and 'set fullscreen no;cycle window-maximized' or 'cycle window-maximized')
				or 'set window-maximized no;cycle fullscreen')
		else
			mp.command(state.fullormaxed and 'set fullscreen no;set window-maximized no' or 'set window-maximized yes')
		end
	end

	local close = {icon = 'close', hover_bg = '2311e8', hover_fg = 'ffffff', command = function() mp.command('quit') end}
	local max = {icon = 'crop_square', command = maximized_command}
	local min = {icon = 'minimize', command = function() mp.command('cycle window-minimized') end}
	self.buttons = options.top_bar_controls == 'left' and {close, max, min} or {min, max, close}

	self:register_observers()
	self:decide_enabled()
	self:update_dimensions()
end

---@return string|nil
local function expand_template(template)
	-- escape ASS, and strip newlines and trailing slashes and trim whitespace
	local tmp = mp.command_native({'expand-text', template}):gsub('\\n', ' '):gsub('[\\%s]+$', ''):gsub('^%s+', '')
	return tmp and tmp ~= '' and ass_escape(tmp) or nil
end

function TopBar:add_template_listener(template, callback)
	local props = get_expansion_props(template)
	for prop, _ in pairs(props) do
		self:observe_mp_property(prop, 'native', callback)
	end
	if not next(props) then callback() end
end

function TopBar:register_observers()
	-- Main title
	if #options.top_bar_title > 0 and options.top_bar_title ~= 'no' then
		if options.top_bar_title == 'yes' then
			local template = nil
			local function update_main_title()
				self.main_title = expand_template(template)
				self:update_render_titles()
			end
			local function remove_template_listener(callback) mp.unobserve_property(callback) end

			self:observe_mp_property('title', 'string', function(_, title)
				remove_template_listener(update_main_title)
				template = title
				if template then
					if template:sub(-6) == ' - mpv' then template = template:sub(1, -7) end
					self:add_template_listener(template, update_main_title)
				end
			end)
		elseif type(options.top_bar_title) == 'string' then
			self:add_template_listener(options.top_bar_title, function()
				self.main_title = expand_template(options.top_bar_title)
				self:update_render_titles()
			end)
		end
	end

	-- Alt title
	if #options.top_bar_alt_title > 0 and options.top_bar_alt_title ~= 'no' then
		self:add_template_listener(options.top_bar_alt_title, function()
			self.alt_title = expand_template(options.top_bar_alt_title)
			self:update_render_titles()
		end)
	end
end

function TopBar:decide_enabled()
	if options.top_bar == 'no-border' then
		self.enabled = not state.border or state.title_bar == false or state.fullscreen
	else
		self.enabled = options.top_bar == 'always'
	end
	self.enabled = self.enabled and (options.top_bar_controls or options.top_bar_title ~= 'no' or state.has_playlist)
end

-- Set titles. Both have to be passed at the same time so that they can be normalized & deduplicated.
function TopBar:update_render_titles()
	local main, alt = self.main_title, self.alt_title

	if main == 'No file' then
		main = t('No file')
	end

	-- Fall back to alt title if main is empty
	if not main or main == '' then
		main, alt = alt, nil
	end

	-- Deduplicate the main and alt titles by checking if one completely
	-- contains the other, and using only the longer one.
	if main and alt and not self.show_alt_as_main then
		local longer_title, shorter_title
		if #main < #alt then
			longer_title, shorter_title = alt, main
		else
			longer_title, shorter_title = main, alt
		end

		local escaped_shorter_title = regexp_escape(shorter_title --[[@as string]])
		if string.match(longer_title --[[@as string]], escaped_shorter_title) then
			main, alt = longer_title, nil
		end
	end

	if self.show_alt_as_main and alt and alt ~= '' then
		main, alt = alt, nil
	end

	self.render_titles.main, self.render_titles.alt = main, alt
	self:update_dimensions()
	request_render()
end

function TopBar:select_current_chapter()
	local current_chapter_index = self.current_chapter and self.current_chapter.index
	local current_chapter
	if state.time and state.chapters then
		_, current_chapter = itable_find(state.chapters, function(c) return state.time >= c.time end, #state.chapters, 1)
	end
	local new_chapter_index = current_chapter and current_chapter.index
	if current_chapter_index ~= new_chapter_index then
		self.current_chapter = current_chapter
		if itable_has(config.top_bar_flash_on, 'chapter') then
			self:flash()
		end
		self:update_dimensions()
	end
end

function TopBar:update_dimensions()
	self.size = round(options.top_bar_size * state.scale)
	self.title_spacing = round(5 * state.scale) -- custom: even gaps between the cards
	self.icon_size = round(self.size * 0.5)
	self.font_size = math.floor((self.size - (math.ceil(self.size * 0.25) * 2)) * options.font_scale)
	self.alt_title_size = round(self.font_size * 1.2)
	self.chapter_size = round(self.font_size * 1.45) -- custom: taller, to match the title card
	local window_border_size = Elements:v('window_border', 'size', 0)
	-- custom: the title card is taller than the bar (two lines) - count it, so moving the mouse
	-- down to the chapter button doesn't hide everything
	local k = state.scale
	local card_h = round(8 * k) * 2 + round(self.font_size * 1.08) + round(round(self.font_size * 0.86) * 1.15)
	local min_hitbox_height = math.max(self.size, card_h + round(8 * k))
	if self.render_titles.alt and options.top_bar_alt_title_place == 'below' then
		min_hitbox_height = min_hitbox_height + self.title_spacing + self.alt_title_size
	end
	if self.current_chapter or state.has_playlist then -- (the row with 2/22 · chapter · time)
		min_hitbox_height = min_hitbox_height + self.title_spacing + self.chapter_size
	end
	self.ax = window_border_size
	self.ay = window_border_size
	self.bx = display.width - window_border_size
	-- We extend the hitbox so that people with low proximity options can still click on chapter button
	self.by = math.max(self.size + window_border_size, min_hitbox_height + round(12 * k))
end

function TopBar:toggle_title()
	if options.top_bar_alt_title_place ~= 'toggle' then return end
	self.show_alt_as_main = not self.show_alt_as_main
	self:update_render_titles()
end

function TopBar:on_prop_time()
	self:select_current_chapter()
end

function TopBar:on_prop_chapters()
	self:select_current_chapter()
end

function TopBar:on_prop_border()
	self:decide_enabled()
	self:update_dimensions()
end

function TopBar:on_prop_title_bar()
	self:decide_enabled()
	self:update_dimensions()
end

function TopBar:on_prop_fullscreen()
	self:decide_enabled()
	self:update_dimensions()
end

function TopBar:on_prop_maximized()
	self:decide_enabled()
	self:update_dimensions()
end

function TopBar:on_prop_has_playlist()
	self:decide_enabled()
	self:update_dimensions()
end

function TopBar:on_display() self:update_dimensions() end

function TopBar:on_options()
	self:decide_enabled()
	self:update_dimensions()
end

function TopBar:render()
	local visibility = self:get_visibility()
	if visibility <= 0 then return end
	-- custom: the shortcuts sheet (H) uses the top of the screen, so the title card stays away meanwhile
	if mp.get_property_native('user-data/help-open') == true then return end
	local ass = assdraw.ass_new()
	-- `by` might be artificially extended so people with low proximity options
	-- can still click on chapter button, so we can't use it for rendering.
	local ax, ay, bx, by = self.ax, self.ay, self.bx, self.ay + self.size
	local margin = math.floor((self.size - self.font_size) / 4)

	-- Window controls
	if options.top_bar_controls then
		local is_left, button_ax = options.top_bar_controls == 'left', 0
		if is_left then
			button_ax = ax
			ax = self.size * #self.buttons
		else
			button_ax = bx - self.size * #self.buttons
			bx = button_ax
		end

		for _, button in ipairs(self.buttons) do
			local rect = {ax = button_ax, ay = ay, bx = button_ax + self.size, by = by}
			local is_hover = get_point_to_rectangle_proximity(cursor, rect) <= 0
			local opacity = is_hover and 1 or config.opacity.controls
			local button_fg = is_hover and (button.hover_fg or bg) or fg
			local button_bg = is_hover and (button.hover_bg or fg) or bg

			cursor:zone('primary_click', rect, button.command)

			local bg_size = self.size - margin
			local bg_ax, bg_ay = rect.ax + (is_left and margin or 0), rect.ay + margin
			local bg_bx, bg_by = bg_ax + bg_size, bg_ay + bg_size

			ass:rect(bg_ax, bg_ay, bg_bx, bg_by, {
				color = button_bg, opacity = visibility * opacity, radius = state.radius,
			})

			ass:icon(bg_ax + bg_size / 2, bg_ay + bg_size / 2, bg_size * 0.5, button.icon, {
				color = button_fg,
				border_color = button_bg,
				opacity = visibility,
				border = options.text_border * state.scale,
			})

			button_ax = button_ax + self.size
		end
	end

	-- Window title
	local main_title, alt_title = self.render_titles.main, self.render_titles.alt
	if main_title or state.has_playlist then
		local padding = round(self.font_size / 2)
		local left_aligned = options.top_bar_controls == 'left'
		local title_ax, title_bx, title_ay = ax + round(8 * state.scale), bx - margin, self.ay + round(8 * state.scale)
		local left_ax = title_ax -- (the chapter row starts at the left edge, under 2/22)
		-- custom: the title as a card like the Next/Previous preview - see-through dark box with an
		-- outline in the player colour; episodes on two lines (show in bold, then "S01 E02 · Title")
		local k = state.scale
		local card_show, card_ep
		if main_title then card_show, card_ep = main_title:match('^(.-)  ·  (.+)$') end
		if not card_show then card_show = main_title end
		local big_size, small_size = round(self.font_size * 1.2), round(self.font_size * 0.98) -- custom: a bit bigger
		local card_pad = round(8 * k)
		-- episode name first (bold), then "Show · S01 E02" underneath
		if card_ep then
			local label, ep_title = card_ep:match('^(.-)  ·  (.+)$')
			if ep_title then card_show, card_ep = ep_title, card_show .. '  ·  ' .. label end
		end
		-- custom: live streams - how long the stream has been live (from Twitch, golive.lua)
		local since = mp.get_property_native('user-data/live') and mp.get_property_number('user-data/live-since') or 0
		if since > 0 and card_ep then
			local up = math.max(0, os.time() - since)
			card_ep = card_ep .. '  ·  ' .. string.format('Live %d:%02d:%02d', math.floor(up / 3600), math.floor(up / 60) % 60, up % 60)
		end
		-- custom: battery (laptops) at the end of the title's second line (golive.lua checks it every minute)
		local bat = mp.get_property_native('user-data/battery')
		if type(bat) == 'table' and bat.pct then
			local b = (bat.charging and 'Charging ' or 'Battery ') .. bat.pct .. '%'
			if bat.pct <= 15 and not bat.charging then b = '{\\1c&H5050FF&}' .. b end
			card_ep = card_ep and (card_ep .. '  ·  ' .. b) or b
		end
		local card_h = card_pad * 2 + big_size + (card_ep and round(small_size * 1.15) or 0)
		local function card(r, op)
			ass:rect(r.ax, r.ay, r.bx, r.by, {color = '000000', radius = round(10 * k), border = math.max(1.5, 1.6 * k),
				border_color = fg, opacity = {primary = (op or 0.45) * visibility, border = 0.75 * visibility}})
		end

		-- Playlist position ("2/22"): custom - drawn in the row under the title, in front of the
		-- chapter and time boxes, same height as them (so the left edges line up)
		local badge_drawn = not state.has_playlist
		local function draw_badge(row_ay)
			badge_drawn = true
			local size = round(self.chapter_size * 0.68) -- custom: a bit bigger
			local text = state.playlist_pos .. ' / ' .. state.playlist_count
			local formatted_text = '{\\b1}' .. state.playlist_pos .. '{\\b0} / ' .. state.playlist_count
			local opts = {size = size, wrap = 2, color = bgt, opacity = visibility,
				border = options.text_border * state.scale, border_color = '000000'}
			-- custom: the Episode List icon in front of "9/10"
			local icon_w = round(self.chapter_size * 0.78)
			local lpad, gap, rpad = round(padding * 0.9), round(self.chapter_size * 0.28), round(padding * 1.05)
			local rect_width = round(text_width(text, opts) + lpad + icon_w + gap + rpad)
			local rect = {ax = left_ax, ay = row_ay, bx = left_ax + rect_width, by = row_ay + self.chapter_size}
			local hovered = get_point_to_rectangle_proximity(cursor, rect) <= 0
			card(rect)
			if hovered then
				ass:rect(rect.ax, rect.ay, rect.bx, rect.by, {color = fg, radius = round(10 * k), opacity = 0.9 * visibility})
				opts.color, opts.border = '000000', 0
			end
			local icx, icy = rect.ax + lpad + icon_w / 2, rect.ay + self.chapter_size / 2
			if _G.uosc_episode_icon then
				-- (drawn at about the bottom button's size: smaller, the three cards blur into one blob)
				local ev = _G.uosc_episode_icon(icx, icy, round(self.chapter_size * 0.78), hovered and '000000' or bgt, '000000',
					string.format('%02X', round(255 * (1 - visibility))), hovered and 0 or options.text_border * state.scale * 0.8)
				for _, e in ipairs(ev) do ass:new_event() ass:append(e) end
			else
				ass:icon(icx, icy, round(self.chapter_size * 0.62), 'video_library', {color = opts.color, opacity = visibility})
			end
			ass:txt(rect.ax + lpad + icon_w + gap, rect.ay + (rect.by - rect.ay) / 2, 4, formatted_text, opts)
			cursor:zone('primary_click', rect, function() mp.command('script-binding episodes/open') end)
			return rect_width
		end

		-- Skip rendering titles if there's not enough horizontal space
		if title_bx - title_ax > self.font_size * 3 and options.top_bar_title ~= 'no' then
			-- Main title
			if main_title then
				local opts = {
					size = self.font_size,
					wrap = 2,
					color = bgt,
					opacity = visibility,
					border = options.text_border * state.scale,
					border_color = bg,
					clip = string.format('\\clip(%d, %d, %d, %d)', self.ax, ay, title_bx, by),
				}
				-- (clipped only at the sides - the card is taller than the bar)
				local cclip = string.format('\\clip(%d, %d, %d, %d)', self.ax, title_ay, title_bx, title_ay + card_h)
				local big = {size = big_size, bold = true, wrap = 2, color = bgt, opacity = visibility,
					border = options.text_border * state.scale * 1.2, border_color = '000000', clip = cclip}
				local small = {size = small_size, wrap = 2, color = bgt, opacity = visibility,
					border = options.text_border * state.scale * 1.2, border_color = '000000', clip = cclip}
				local pad_x = round(14 * k)
				local rect_ideal_width = round(math.max(text_width(card_show, big), card_ep and text_width(card_ep, small) or 0) + pad_x * 2)
				local rect_width = math.min(rect_ideal_width, title_bx - title_ax)
				local ax = left_aligned and title_bx - rect_width or title_ax
				local title_rect = {ax = ax, ay = title_ay, bx = ax + rect_width, by = title_ay + card_h}

				if options.top_bar_alt_title_place == 'toggle' then
					cursor:zone('primary_click', title_rect, function() self:toggle_title() end)
				end

				card(title_rect)
				local x = ax + pad_x
				ass:txt(x, title_rect.ay + card_pad + big_size / 2, 4, card_show, big)
				if card_ep then ass:txt(x, title_rect.ay + card_pad + big_size + round(small_size * 0.6), 4, card_ep, small) end
				title_ay = title_rect.by + self.title_spacing
			end

			-- Alt title
			if alt_title and options.top_bar_alt_title_place == 'below' then
				local by = title_ay + self.alt_title_size
				local opts = {
					size = round(self.alt_title_size * 0.77),
					wrap = 2,
					color = bgt,
					border = options.text_border * state.scale,
					border_color = bg,
					opacity = visibility,
				}
				local rect_ideal_width = round(text_width(alt_title, opts) + padding * 2)
				local rect_width = math.min(rect_ideal_width, title_bx - title_ax)
				local ax = left_aligned and title_bx - rect_width or title_ax
				local bx = ax + rect_width
				opts.clip = string.format('\\clip(%d, %d, %d, %d)', title_ax, title_ay, bx, by)
				ass:rect(ax, title_ay, bx, by, {
					color = bg, opacity = visibility * config.opacity.title, radius = state.radius,
				})
				local align = left_aligned and rect_ideal_width == rect_width and 6 or 4
				local x = align == 6 and bx - padding or ax + padding
				ass:txt(x, title_ay + self.alt_title_size / 2, align, alt_title, opts)
				title_ay = by + self.title_spacing
			end

			-- Current chapter
			if self.current_chapter then
				local padding_half = round(padding / 2)
				-- custom: a clean chapter button: "1 / 5" with a list icon (+ its name when it has a real one)
				local ct = self.current_chapter.title or ''
				local generic = ct == '' or ct:lower():match('^no scene') or ct:lower():match('^chapter%s*%d+$')
					or ct:match('^%d+$') or ct:lower():match('^scene%s*%d+$') or ct:match('^%d+:%d+')
				local count = state.chapters and #state.chapters or 0
				local text = self.current_chapter.index .. ' / ' .. count .. (generic and '' or ('  ·  ' .. ct))
				local next_chapter = state.chapters[self.current_chapter.index + 1]
				local chapter_end = next_chapter and next_chapter.time or state.duration or 0
				local remaining_time = ((state.time or 0) - chapter_end) /
					(options.destination_time == 'time-remaining' and 1 or state.speed)
				local remaining_human = format_time(remaining_time, math.max(60, math.abs(remaining_time))) -- (always m:ss)
				local opts = {
					size = round(self.chapter_size * 0.68), -- custom: a bit bigger (same as the 11/22 chip)
					wrap = 2,
					color = bgt,
					border = options.text_border * state.scale,
					border_color = bg,
					opacity = visibility * 0.8,
				}
				local remaining_width = timestamp_width(remaining_human, opts)
				local time_icon_w = round(self.chapter_size * 0.7) -- custom: a clock icon in front of the time
				local t_lpad, t_gap, t_rpad = round(padding * 0.85), round(self.chapter_size * 0.18), round(padding * 0.85)
				local remaining_box_width = remaining_width + t_lpad + time_icon_w + t_gap + t_rpad

				if not badge_drawn then left_ax = left_ax + draw_badge(title_ay) + self.title_spacing end
				-- Title
				local max_bx = title_bx - remaining_box_width - self.title_spacing
				-- custom: looks like a button - a chapters icon in front, brighter on hover
				local icon_w = round(self.chapter_size * 0.75)
				local rect_ideal_width = round(text_width(text, opts) + padding * 2 + icon_w)
				local rect_width = math.min(rect_ideal_width, max_bx - left_ax)
				local ax = left_aligned and title_bx - rect_width or left_ax
				local rect = {
					ax = ax,
					ay = title_ay,
					bx = ax + rect_width,
					by = title_ay + self.chapter_size,
				}
				opts.clip = string.format('\\clip(%d, %d, %d, %d)', left_ax, title_ay, rect.bx, rect.by)
				local hover_rect = {ax = rect.ax, ay = rect.ay, bx = rect.bx + self.title_spacing + remaining_box_width, by = rect.by}
				local hovered = get_point_to_rectangle_proximity(cursor, hover_rect) <= 0
				card(rect)
				if hovered then ass:rect(rect.ax, rect.ay, rect.bx, rect.by, {color = fg, radius = round(10 * k), opacity = 0.9 * visibility}) end
				local tcol = hovered and '000000' or bgt
				ass:icon(rect.ax + padding + icon_w / 2 - round(2 * state.scale), rect.ay + self.chapter_size / 2, round(self.chapter_size * 0.62),
					'format_list_bulleted', {color = tcol, opacity = visibility})
				opts.color = tcol
				opts.border = hovered and 0 or opts.border
				local align = 4
				local x = rect.ax + padding + icon_w
				ass:txt(x, rect.ay + self.chapter_size / 2, align, text, opts)
				opts.color = bgt
				opts.border = options.text_border * state.scale

				-- Time
				local time_ax = left_aligned
					and rect.ax - self.title_spacing - remaining_box_width or rect.bx + self.title_spacing
				local time_bx = time_ax + remaining_box_width
				opts.clip = nil
				card({ax = time_ax, ay = rect.ay, bx = time_bx, by = rect.by})
				ass:icon(time_ax + t_lpad + time_icon_w / 2, rect.ay + self.chapter_size / 2, round(self.chapter_size * 0.58),
					'schedule', {color = bgt, opacity = visibility * 0.8})
				ass:txt(time_ax + t_lpad + time_icon_w + t_gap, rect.ay + self.chapter_size / 2, 4, remaining_human, opts)

				-- Click action
				rect.bx = time_bx
				cursor:zone('primary_click', rect, function() mp.command('script-binding episodes/chapters') end)

				title_ay = rect.by + self.title_spacing
			end
		end
		if not badge_drawn and main_title then
			draw_badge(title_ay)
			title_ay = title_ay + self.chapter_size + self.title_spacing
		end
		self.title_by = title_ay - 1
	else
		self.title_by = ay
	end

	return ass
end

return TopBar
