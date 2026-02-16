local M = {}

local ns = vim.api.nvim_create_namespace("nvim_hebrew")
local active_bufs = {}
local hebrew_mode_bufs = {}

M.config = {
    auto_overlay = true, -- auto-detect Hebrew and apply overlay on BufReadPost
    highlight = nil, -- highlight group for overlayed text (nil = inherit)
    filetypes = nil, -- nil = all, or { "html", "vue", "tsx", ... }
    keymap = "hebrewp", -- keyboard mapping for Hebrew input
}

---------------------------------------------------------------------------
-- UTF-8 helpers
---------------------------------------------------------------------------

local function blen(b)
    if b < 0x80 then return 1
    elseif b < 0xC0 then return 1
    elseif b < 0xE0 then return 2
    elseif b < 0xF0 then return 3
    else return 4 end
end

local function utf8_rev(s)
    local t, i = {}, 1
    while i <= #s do
        local n = blen(s:byte(i))
        t[#t + 1] = s:sub(i, i + n - 1)
        i = i + n
    end
    for j = 1, math.floor(#t / 2) do
        t[j], t[#t - j + 1] = t[#t - j + 1], t[j]
    end
    return table.concat(t)
end

---------------------------------------------------------------------------
-- Hebrew detection
---------------------------------------------------------------------------

--- Check if byte position is a Hebrew character (U+0590-U+05FF)
local function is_heb(s, p)
    local a, b = s:byte(p, p + 1)
    if not (a and b) then return false end
    return (a == 0xD6 and b >= 0x90 and b <= 0xBF)
        or (a == 0xD7 and b >= 0x80 and b <= 0xBF)
end

--- Weak characters that can sit between Hebrew chars within a single run
local W = {}
for _, c in ipairs({ 0x20, 0x09, 0x2C, 0x2E, 0x3A, 0x3B, 0x21, 0x3F, 0x2D }) do
    W[c] = true -- space, tab, , . : ; ! ? -
end
for c = 0x30, 0x39 do W[c] = true end -- digits

--- Punctuation that should be included at run boundaries
local P = {}
for _, c in ipairs({ 0x21, 0x2C, 0x2E, 0x3A, 0x3B, 0x3F, 0x2D }) do
    P[c] = true -- ! , . : ; ? -
end

--- Skip over an HTML tag at position p, return position after '>' or nil
local function skip_tag(line, p, len)
    if p <= len and line:byte(p) == 0x3C then
        local tag_end = line:find(">", p, true)
        if tag_end then return tag_end + 1 end
    end
    return nil
end

---------------------------------------------------------------------------
-- Core: find Hebrew runs in a line
-- Returns list of sub-segments: { {s, e}, {s, e}, ... } per run
-- Each run is a list of sub-segments (split by HTML tags)
---------------------------------------------------------------------------

local function find_runs(line)
    local runs, i, len = {}, 1, #line
    while i <= len do
        if is_heb(line, i) then
            local segs = {}
            local seg_s, seg_e = i, i + 1
            local j = i + 2

            while j <= len do
                if is_heb(line, j) then
                    seg_e = j + 1; j = j + 2
                elseif W[line:byte(j)] then
                    j = j + 1
                else
                    -- Check for HTML tag that might have Hebrew after it
                    local after_tag = skip_tag(line, j, len)
                    if after_tag then
                        -- Include trailing punctuation before closing this sub-segment
                        local tp = seg_e + 1
                        while tp < j and P[line:byte(tp)] do
                            seg_e = tp; tp = tp + 1
                        end
                        segs[#segs + 1] = { s = seg_s, e = seg_e }
                        j = after_tag
                        -- Skip whitespace after tag
                        while j <= len and line:byte(j) == 0x20 do j = j + 1 end
                        -- Continue run if more Hebrew follows
                        if j <= len and is_heb(line, j) then
                            seg_s = j; seg_e = j + 1; j = j + 2
                        else
                            seg_s = nil
                            break
                        end
                    else
                        break
                    end
                end
            end

            -- Close final sub-segment with trailing punctuation
            if seg_s then
                local tp = seg_e + 1
                while tp <= len and P[line:byte(tp)] do
                    seg_e = tp; tp = tp + 1
                end
                segs[#segs + 1] = { s = seg_s, e = seg_e }
            end

            runs[#runs + 1] = segs
            -- Advance past the entire run
            local max_e = 0
            for _, seg in ipairs(segs) do
                if seg.e > max_e then max_e = seg.e end
            end
            i = max_e + 1
        else
            i = i + blen(line:byte(i))
        end
    end
    return runs
end

--- Return line with Hebrew runs reversed
local function fix_line(line)
    local runs = find_runs(line)
    if #runs == 0 then return line end
    -- Flatten all sub-segments, sorted by position
    local segs = {}
    for _, run in ipairs(runs) do
        for _, seg in ipairs(run) do
            segs[#segs + 1] = seg
        end
    end
    table.sort(segs, function(a, b) return a.s < b.s end)
    -- Build result
    local parts, prev = {}, 1
    for _, seg in ipairs(segs) do
        if seg.s > prev then parts[#parts + 1] = line:sub(prev, seg.s - 1) end
        parts[#parts + 1] = utf8_rev(line:sub(seg.s, seg.e))
        prev = seg.e + 1
    end
    if prev <= #line then parts[#parts + 1] = line:sub(prev) end
    return table.concat(parts)
end

---------------------------------------------------------------------------
-- Public API: Fix (permanent buffer modification)
---------------------------------------------------------------------------

--- Fix backward Hebrew in the entire buffer or a range of lines
function M.fix_buffer(bufnr, line1, line2)
    bufnr = bufnr or 0
    line1 = line1 or 1
    line2 = line2 or vim.api.nvim_buf_line_count(bufnr)
    local lines = vim.api.nvim_buf_get_lines(bufnr, line1 - 1, line2, false)
    local out, changed = {}, false
    for _, l in ipairs(lines) do
        local f = fix_line(l)
        if f ~= l then changed = true end
        out[#out + 1] = f
    end
    if changed then
        vim.api.nvim_buf_set_lines(bufnr, line1 - 1, line2, false, out)
        M.clear(bufnr)
        vim.notify("[nvim-hebrew] Hebrew text fixed", vim.log.levels.INFO)
    else
        vim.notify("[nvim-hebrew] No backward Hebrew found", vim.log.levels.INFO)
    end
end

---------------------------------------------------------------------------
-- Public API: Overlay (virtual text, non-destructive)
---------------------------------------------------------------------------

function M.overlay(bufnr)
    bufnr = bufnr or 0
    vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
    local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    local hl, any = M.config.highlight, false
    for i, line in ipairs(lines) do
        for _, run in ipairs(find_runs(line)) do
            for _, seg in ipairs(run) do
                any = true
                local rev = utf8_rev(line:sub(seg.s, seg.e))
                local vt = hl and { { rev, hl } } or { { rev } }
                vim.api.nvim_buf_set_extmark(bufnr, ns, i - 1, seg.s - 1, {
                    virt_text = vt,
                    virt_text_pos = "overlay",
                    end_col = seg.e,
                })
            end
        end
    end
    active_bufs[bufnr] = any or nil
end

function M.clear(bufnr)
    bufnr = bufnr or 0
    vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
    active_bufs[bufnr] = nil
end

function M.toggle_overlay(bufnr)
    bufnr = bufnr or 0
    if active_bufs[bufnr] then M.clear(bufnr) else M.overlay(bufnr) end
end

---------------------------------------------------------------------------
-- Public API: Hebrew edit mode
---------------------------------------------------------------------------

function M.enable_edit_mode(bufnr)
    bufnr = bufnr or 0
    vim.bo[bufnr].keymap = M.config.keymap
    vim.wo.rightleft = true
    vim.wo.revins = true
    hebrew_mode_bufs[bufnr] = true
    vim.notify("[nvim-hebrew] Hebrew edit mode ON", vim.log.levels.INFO)
end

function M.disable_edit_mode(bufnr)
    bufnr = bufnr or 0
    vim.bo[bufnr].keymap = ""
    vim.wo.rightleft = false
    vim.wo.revins = false
    hebrew_mode_bufs[bufnr] = nil
    vim.notify("[nvim-hebrew] Hebrew edit mode OFF", vim.log.levels.INFO)
end

function M.toggle_edit_mode(bufnr)
    bufnr = bufnr or 0
    if hebrew_mode_bufs[bufnr] then
        M.disable_edit_mode(bufnr)
    else
        M.enable_edit_mode(bufnr)
    end
end

--- Check if Hebrew edit mode is active (useful for statusline)
function M.is_edit_mode(bufnr)
    bufnr = bufnr or vim.api.nvim_get_current_buf()
    return hebrew_mode_bufs[bufnr] == true
end

--- Statusline component: returns "HE" when Hebrew mode is active, "" otherwise
function M.statusline()
    if hebrew_mode_bufs[vim.api.nvim_get_current_buf()] then
        return "HE"
    end
    return ""
end

---------------------------------------------------------------------------
-- Expose fix_line for scripting
---------------------------------------------------------------------------
M.fix_line = fix_line

---------------------------------------------------------------------------
-- Setup
---------------------------------------------------------------------------

function M.setup(opts)
    M.config = vim.tbl_deep_extend("force", M.config, opts or {})

    -- Commands
    vim.api.nvim_create_user_command("HebrewFix", function(o)
        if o.range > 0 then
            M.fix_buffer(0, o.line1, o.line2)
        else
            M.fix_buffer()
        end
    end, { desc = "Fix backward Hebrew in buffer", range = true })

    vim.api.nvim_create_user_command("HebrewToggle", function()
        M.toggle_overlay()
    end, { desc = "Toggle Hebrew overlay" })

    vim.api.nvim_create_user_command("HebrewOverlay", function()
        M.overlay()
    end, { desc = "Apply Hebrew overlay" })

    vim.api.nvim_create_user_command("HebrewClear", function()
        M.clear()
    end, { desc = "Clear Hebrew overlay" })

    vim.api.nvim_create_user_command("HebrewEditToggle", function()
        M.toggle_edit_mode()
    end, { desc = "Toggle Hebrew edit mode" })

    vim.api.nvim_create_user_command("HebrewEditOn", function()
        M.enable_edit_mode()
    end, { desc = "Enable Hebrew edit mode" })

    vim.api.nvim_create_user_command("HebrewEditOff", function()
        M.disable_edit_mode()
    end, { desc = "Disable Hebrew edit mode" })

    -- Auto-overlay on file open
    if M.config.auto_overlay then
        local g = vim.api.nvim_create_augroup("NvimHebrew", { clear = true })
        vim.api.nvim_create_autocmd({ "BufReadPost", "BufEnter" }, {
            group = g,
            callback = function(ev)
                -- Skip if already has overlays
                if active_bufs[ev.buf] then return end
                -- Filetype filter
                if M.config.filetypes then
                    if not vim.tbl_contains(M.config.filetypes, vim.bo[ev.buf].filetype) then
                        return
                    end
                end
                vim.schedule(function()
                    if not vim.api.nvim_buf_is_valid(ev.buf) then return end
                    -- Quick scan: only apply if buffer actually has Hebrew
                    local lines = vim.api.nvim_buf_get_lines(ev.buf, 0, -1, false)
                    for _, line in ipairs(lines) do
                        local p = 1
                        while p <= #line do
                            if is_heb(line, p) then
                                M.overlay(ev.buf)
                                return
                            end
                            p = p + blen(line:byte(p))
                        end
                    end
                end)
            end,
        })
        vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
            group = g,
            callback = function(ev)
                if active_bufs[ev.buf] then
                    vim.schedule(function()
                        if vim.api.nvim_buf_is_valid(ev.buf) then M.overlay(ev.buf) end
                    end)
                end
            end,
        })
    end

    -- Auto-disable Hebrew edit mode when leaving buffer
    vim.api.nvim_create_autocmd("BufLeave", {
        callback = function(ev)
            if hebrew_mode_bufs[ev.buf] then
                -- Reset window-local options so other buffers aren't affected
                vim.wo.rightleft = false
                vim.wo.revins = false
            end
        end,
    })

    -- Restore Hebrew edit mode when re-entering buffer
    vim.api.nvim_create_autocmd("BufEnter", {
        callback = function(ev)
            if hebrew_mode_bufs[ev.buf] then
                vim.wo.rightleft = true
                vim.wo.revins = true
            end
        end,
    })
end

return M
