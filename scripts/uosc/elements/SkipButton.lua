-- custom: "Skip intro" / "Next episode" (or "Skip ending" on the last one) button floating above the bottom-right of the video
-- (shown by skipintro.lua through the user-data/skip-kind property). Click = skip, same as Enter.
local Element = require('elements/Element')

---@class SkipButton : Element
local SkipButton = class(Element)

function SkipButton:new() return Class.new(self) --[[@as SkipButton]] end
function SkipButton:init()
	Element.init(self, 'skip_button', {render_order = 8})
	self.kind = ''
	self.scene = 0 -- start of a post-credits scene (0 = none): second button left of the main one
	self.ignores_curtain = false
	-- read as a native value: read as 'string', mpv returns the empty value as '""' (with quotes)
	self:observe_mp_property('user-data/skip-kind', 'native', function(_, value)
		self.kind = (value == 'intro' or value == 'outro' or value == 'next') and value or ''
		self:update_dimensions()
		request_render()
	end)
	self.scene_mid = false
	self:observe_mp_property('user-data/skip-scene-mid', 'native', function(_, value)
		self.scene_mid = value == true
		self:update_dimensions()
		request_render()
	end)
	self:observe_mp_property('user-data/skip-scene', 'native', function(_, value)
		self.scene = type(value) == 'number' and value or 0
		self:update_dimensions()
		request_render()
	end)
end

function SkipButton:label()
	return ({intro = 'Skip Intro', outro = 'Skip Ending', next = 'Next Episode'})[self.kind] or 'Skip Intro'
end
function SkipButton:scene_label() return self.scene_mid and 'Mid-Credits Scene' or 'Post-Credits Scene' end
function SkipButton:has_scene() return self.scene > 0 and (self.kind == 'next' or self.kind == 'outro') end

function SkipButton:pill_width(label)
	return text_width(label, {size = self.font_size, bold = true}) + self.h * 1.25 + round(26 * state.scale)
end

function SkipButton:update_dimensions()
	local s = state.scale
	self.font_size = round(19 * s * options.font_scale)
	self.h = round(42 * s)
	self.gap = round(12 * s)
	self.main_w = self:pill_width(self:label())
	self.scene_w = self:has_scene() and self:pill_width(self:scene_label()) or 0
	-- two buttons: stacked (scene button above the main one), both as wide as the wider one
	local w = math.max(self.main_w, self.scene_w)
	local stack = self.scene_w > 0 and self.h + self.gap or 0
	local margin = round(24 * s)
	local bottom = Elements:v('controls', 'ay') or Elements:v('timeline', 'ay') or display.height
	self:set_coordinates(display.width - margin - w, bottom - round(18 * s) - self.h - stack, display.width - margin, bottom - round(18 * s))
end
function SkipButton:on_display() self:update_dimensions() end
function SkipButton:on_controls_reflow() self:update_dimensions() end
function SkipButton:on_options() self:update_dimensions() end

function SkipButton:get_visibility() return self.kind ~= '' and 1 or 0 end

-- one pill: dark glass normally, player colour on hover
local function pill(ass, ax, ay, bx, by, s, hover, icon, label, font_size)
	local h = by - ay
	ass:new_event()
	ass:append(string.format('{\\pos(0,0)\\rDefault\\an7\\bord%d\\blur%d\\1c&H000000&\\3c&H000000&}',
		math.max(1, round(2 * s)), math.max(2, round(5 * s))))
	ass:opacity({primary = 0, border = 0.45})
	ass:draw_start()
	ass:round_rect_cw(ax, ay, bx, by, h * 0.28)
	ass:draw_stop()

	ass:rect(ax, ay, bx, by, {
		color = hover and fg or '000000', radius = h * 0.28, opacity = hover and 0.95 or 0.55, -- custom: player colour on hover
	})
	ass:new_event()
	ass:append(string.format('{\\pos(0,0)\\rDefault\\an7\\blur0.4\\bord%.2f\\1c&H%s&\\3c&H%s&}', math.max(1.5, 1.5 * s), fg, fg))
	ass:opacity({primary = 0, border = 0.85})
	ass:draw_start()
	ass:round_rect_cw(ax, ay, bx, by, h * 0.28)
	ass:draw_stop()

	local fgc = hover and '000000' or fg
	local pad = round(16 * s)
	ass:icon(ax + pad + h * 0.3, (ay + by) / 2, h * 0.62, icon, {color = fgc, opacity = 1})
	ass:txt(ax + pad + h * 0.62 + round(8 * s), (ay + by) / 2, 4, label, {
		size = font_size, color = fgc, bold = true, opacity = 1,
	})
end

function SkipButton:render()
	if self.kind == '' then return end
	local ass = assdraw.ass_new()
	local s = state.scale
	local by, bx, ax = self.by, self.bx, self.ax
	local ay = by - self.h

	local main = {ax = ax, ay = ay, bx = bx, by = by}
	cursor:zone('primary_click', main, function() mp.command('script-binding skipintro/skip') end)
	pill(ass, main.ax, ay, bx, by, s, get_point_to_rectangle_proximity(cursor, main) <= 0, 'skip_next', self:label(), self.font_size)

	if self:has_scene() and self.scene_w > 0 then
		local sc = {ax = ax, ay = ay - self.gap - self.h, bx = bx, by = ay - self.gap}
		cursor:zone('primary_click', sc, function() mp.command('script-binding skipintro/scene') end)
		pill(ass, sc.ax, sc.ay, sc.bx, sc.by, s, get_point_to_rectangle_proximity(cursor, sc) <= 0, 'movie', self:scene_label(), self.font_size)
	end
	return ass
end

return SkipButton
