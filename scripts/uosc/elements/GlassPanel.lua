-- custom: the floating "glass" panel behind the controls (like the liquid-glass mpv builds):
-- one rounded, see-through dark card with a thin light edge, lifted off the window edges,
-- with a small info line on top (title on the left; resolution, codec, HDR, fps on the right).
-- The timeline and buttons are placed inside it by Timeline.lua / Controls.lua (see GLASS in main.lua).
local Element = require('elements/Element')

---@class GlassPanel : Element
local GlassPanel = class(Element)

function GlassPanel:new() return Class.new(self) --[[@as GlassPanel]] end
function GlassPanel:init()
	Element.init(self, 'glass_panel', {render_order = 0.5, ignores_curtain = false})
	self.title, self.info = '', ''
	local function refresh() self:update_info() request_render() end
	for _, p in ipairs({'media-title', 'video-params', 'video-format', 'container-fps', 'path'}) do
		mp.observe_property(p, 'native', refresh)
	end
	self:register_disposer(function() mp.unobserve_property(refresh) end)
end

function GlassPanel:update_info()
	self.title = mp.get_property('media-title', '') or ''
	local parts = {}
	local vp = mp.get_property_native('video-params') or {}
	local w, h = vp.w, vp.h
	if w and h and w > 0 then parts[#parts + 1] = w .. ' x ' .. h end
	local gamma = vp.gamma or ''
	if gamma == 'pq' or gamma == 'hlg' then parts[#parts + 1] = 'HDR' end
	local fmt = (mp.get_property('video-format') or ''):upper()
	if fmt ~= '' and not mp.get_property_native('current-tracks/video/image') then
		if fmt == 'H264' then fmt = 'H.264' elseif fmt == 'HEVC' then fmt = 'HEVC' end
		parts[#parts + 1] = fmt
	end
	local fps = mp.get_property_number('container-fps')
	if fps and fps > 0 then parts[#parts + 1] = string.format('%.3f', fps):gsub('0+$', ''):gsub('%.$', '') .. ' FPS' end
	self.info = table.concat(parts, '  |  ')
end

function GlassPanel:get_visibility()
	local c, t = Elements.controls, Elements.timeline
	local v = 0
	if c and c.enabled then v = math.max(v, c:get_visibility()) end
	if t and t.enabled then v = math.max(v, t:get_visibility()) end
	return v
end

function GlassPanel:render()
	local c, t = Elements.controls, Elements.timeline
	if not GLASS or not c or not c.enabled then return end
	local visibility = self:get_visibility()
	if visibility <= 0 then return end
	local s = state.scale
	local wb = Elements:v('window_border', 'size', 0)
	local m, pad, info_h = round(GLASS.margin * s), round(GLASS.pad * s), round(GLASS.info * s)
	local ax, bx, by = wb + m, display.width - wb - m, display.height - wb - m
	local top_y = (t and t.enabled) and t.ay or c.ay
	local ay = top_y - pad - info_h
	local ass = assdraw.ass_new()

	-- the card: dark see-through fill + thin light edge
	ass:rect(ax, ay, bx, by, {
		color = GLASS.fill, border = math.max(1, round(s)), border_color = 'FFFFFF',
		opacity = {primary = GLASS.fill_opacity * visibility, border = 0.16 * visibility},
		radius = round(GLASS.radius * s),
	})
	-- a faint light sheen on the top part
	ass:rect(ax + 1, ay + 1, bx - 1, ay + info_h + pad, {
		color = 'FFFFFF', opacity = 0.035 * visibility, radius = round(GLASS.radius * s),
	})

	-- info line
	local fs = round(12.5 * s)
	local ty = ay + pad + info_h / 2
	local lx, rx = ax + pad + round(4 * s), bx - pad - round(4 * s)
	local info_w = 0
	if self.info ~= '' then
		local opts = {size = fs, color = 'FFFFFF', opacity = 0.62 * visibility, bold = false}
		info_w = text_width(self.info, opts)
		ass:txt(rx, ty, 6, self.info, opts)
	end
	if self.title ~= '' then
		local clip = string.format('\\clip(%d,%d,%d,%d)', lx, ay, math.max(lx, rx - info_w - round(24 * s)), by)
		ass:txt(lx, ty, 4, self.title, {size = fs, color = 'FFFFFF', opacity = 0.9 * visibility, bold = true, clip = clip})
	end
	return ass
end

return GlassPanel
