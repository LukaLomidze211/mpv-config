-- custom: "Skip intro" / "Next episode" (or "Skip ending" on the last one) button floating above the bottom-right of the video
-- (shown by skipintro.lua through the user-data/skip-kind property). Click = skip, same as Enter.
local Element = require('elements/Element')

---@class SkipButton : Element
local SkipButton = class(Element)

function SkipButton:new() return Class.new(self) --[[@as SkipButton]] end
function SkipButton:init()
	Element.init(self, 'skip_button', {render_order = 8})
	self.kind = ''
	self.ignores_curtain = false
	-- read as a native value: read as 'string', mpv returns the empty value as '""' (with quotes)
	self:observe_mp_property('user-data/skip-kind', 'native', function(_, value)
		self.kind = (value == 'intro' or value == 'outro' or value == 'next') and value or ''
		self:update_dimensions()
		request_render()
	end)
end

function SkipButton:label()
	return ({intro = 'Skip intro', outro = 'Skip ending', next = 'Next episode'})[self.kind] or 'Skip intro'
end

function SkipButton:update_dimensions()
	local s = state.scale
	self.font_size = round(19 * s * options.font_scale)
	self.h = round(42 * s)
	local w = text_width(self:label(), {size = self.font_size, bold = true}) + self.h * 1.25 + round(26 * s)
	local margin = round(24 * s)
	local bottom = Elements:v('controls', 'ay') or Elements:v('timeline', 'ay') or display.height
	self:set_coordinates(display.width - margin - w, bottom - round(18 * s) - self.h, display.width - margin, bottom - round(18 * s))
end
function SkipButton:on_display() self:update_dimensions() end
function SkipButton:on_controls_reflow() self:update_dimensions() end
function SkipButton:on_options() self:update_dimensions() end

function SkipButton:get_visibility() return self.kind ~= '' and 1 or 0 end

function SkipButton:render()
	if self.kind == '' then return end
	local ass = assdraw.ass_new()
	local hover = self.proximity_raw <= 0
	local ax, ay, bx, by = self.ax, self.ay, self.bx, self.by
	local h = by - ay
	local s = state.scale

	cursor:zone('primary_click', self, function() mp.command('script-binding skipintro/skip') end)

	-- soft shadow, then the pill: dark glass normally, solid white on hover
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

	-- icon + text
	local fgc = hover and '000000' or fg
	local pad = round(16 * s)
	ass:icon(ax + pad + h * 0.3, (ay + by) / 2, h * 0.62, 'skip_next', {color = fgc, opacity = 1})
	ass:txt(ax + pad + h * 0.62 + round(8 * s), (ay + by) / 2, 4, self:label(), {
		size = self.font_size, color = fgc, bold = true, opacity = 1,
	})
	return ass
end

return SkipButton
