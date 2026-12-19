-- NetEase Cloud Music, music.163.com: lyrics with times, some timed word by word, with
-- Chinese translations and readings.

local SEARCH = "https://music.163.com/api/search/get"
local LYRIC = "https://music.163.com/api/song/lyric"

-- What NetEase writes in place of lyrics.
local INSTRUMENTAL = "纯音乐，请欣赏"
local NO_TEXT = "暂无文本歌词"
-- Lines that credit people: one of these, then a colon.
local CREDITS = {
    "作词", "作詞", "作曲", "编曲", "制作人", "作曲、编曲", "专集", "监制", "弦乐编写", "弦乐监制", "弦乐",
    "弦乐录音", "人声录音", "音乐制作助理", "和声编写", "和声", "音频编辑", "混音师", "母带工程师",
    "混音工作室", "母带工作室", "co-arrangement", "acoustic piano", "strings", "backing vocals",
    "recording & mixing engineer", "vocal recording engineer",
}
-- The LRC tags that are not words.
local TAGS = { "ti", "ar", "al", "au", "by", "length", "offset", "re", "tool", "ve", "lang" }

local function trimmed(value)
    return (string.gsub(value, "^%s*(.-)%s*$", "%1"))
end

-- A string with something in it, or nil.
local function worded(value)
    if type(value) == "string" and string.find(value, "%S") then
        return value
    end
    return nil
end

local function named(value)
    return if type(value) == "string" then value else ""
end

local function get(url, query)
    local answer = rufin.http.request({ url = url, query = query })
    if answer.status < 200 or answer.status >= 300 then
        error("NetEase answered " .. answer.status)
    end
    local decoded = rufin.json.decode(answer.body)
    return if type(decoded) == "table" then decoded else {}
end

-- Whether a line's words are sung: not empty, not NetEase's placeholders, not a credit.
local function sung(text)
    text = trimmed(text)
    if text == "" or text == INSTRUMENTAL or string.find(text, NO_TEXT, 1, true) then
        return false
    end
    for _, label in CREDITS do
        if string.sub(text, 1, #label) == label then
            local tail = string.gsub(string.sub(text, #label + 1), "^%s+", "")
            if string.sub(tail, 1, 1) == ":" or string.sub(tail, 1, 3) == "：" then
                return false
            end
        end
    end
    return true
end

-- The words of one LRC line: what follows its times. Nil for a tag such as [ar:Artist].
local function words(line)
    line = trimmed(line)
    if line == "" then
        return nil
    end
    local rest, timed = line, false
    while true do
        local time = string.match(rest, "^%[%d+:%d+[%.:]?%d*%]")
        if not time then
            break
        end
        rest, timed = trimmed(string.sub(rest, #time + 1)), true
    end
    if timed then
        return rest
    end
    if string.match(line, "^%[%d+:") then
        return nil
    end
    local tag = string.match(line, "^%[%s*(%a+)%s*:.*%]$")
    if tag and table.find(TAGS, string.lower(tag)) then
        return nil
    end
    return line
end

-- An LRC text with only its sung lines.
local function sung_lines(text)
    local kept = {}
    for line in string.gmatch(text, "[^\r\n]+") do
        local found = words(line)
        if found and sung(found) then
            table.insert(kept, line)
        end
    end
    return table.concat(kept, "\n")
end

-- Whether a text says the song has no words: it is marked so, and nothing in it is sung.
local function marks_instrumental(text)
    local marked = false
    for line in string.gmatch(text, "[^\r\n]+") do
        local found = words(line)
        if found then
            if sung(found) then
                return false
            end
            marked = marked or trimmed(found) == INSTRUMENTAL
        elseif string.match(string.lower(trimmed(line)), "^%[%s*au%s*:%s*instrumental%s*%]$") then
            marked = true
        end
    end
    return marked
end

local function time(millis)
    return string.format("%02d:%02d.%03d", millis // 60000, millis % 60000 // 1000, millis % 1000)
end

-- Where a word's time ends when one starts at `position`: `(start,length,…)`.
local function word_time(text, position)
    local _, last, start, length, more = string.find(text, "^%((%d+),(%d+)([^%)]*)%)", position)
    if last and (more == "" or string.sub(more, 1, 1) == ",") then
        return last, tonumber(start), tonumber(length)
    end
    return nil
end

-- One line of NetEase's word-by-word lyrics, `[start,length](start,length,0)word(start,…`, as
-- an LRC line with a time before each word and its end after it. Also its words alone.
local function word_timed(line)
    local start, rest = string.match(line, "^%[(%d+),%d+[^%]]*%](.*)$")
    if not start then
        return nil
    end
    local parts, text = { "[" .. time(tonumber(start)) .. "]" }, {}
    local position = 1
    while string.sub(rest, position, position) == "(" do
        local last, from, length = word_time(rest, position)
        if not last then
            return nil
        end
        -- The word runs to the next time; a bracket that is no time is part of it.
        local next, seek = #rest + 1, last + 1
        while true do
            local open = string.find(rest, "(", seek, true)
            if not open then
                break
            end
            if word_time(rest, open) then
                next = open
                break
            end
            seek = open + 1
        end
        local word = string.sub(rest, last + 1, next - 1)
        table.insert(parts, "<" .. time(from) .. ">" .. word .. "<" .. time(from + length) .. ">")
        table.insert(text, word)
        position = next
    end
    if #text == 0 then
        return nil
    end
    return table.concat(parts), table.concat(text)
end

return {
    lyrics_search = function(song)
        local asked = {}
        if worded(song.artist) then
            table.insert(asked, trimmed(song.artist))
        end
        if worded(song.title) then
            table.insert(asked, trimmed(song.title))
        end
        if #asked == 0 then
            return {}
        end
        local answer = get(SEARCH, { s = table.concat(asked, " "), type = "1", limit = "5", offset = "0" })
        local songs = type(answer.result) == "table" and answer.result.songs
        local found = {}
        for _, entry in if type(songs) == "table" then songs else {} do
            if type(entry) == "table" and type(entry.id) == "number" then
                local artists = {}
                for _, artist in if type(entry.artists) == "table" then entry.artists else {} do
                    if type(artist) == "table" and worded(artist.name) then
                        table.insert(artists, artist.name)
                    end
                end
                table.insert(found, {
                    id = string.format("%d", entry.id),
                    title = named(entry.name),
                    artist = table.concat(artists, ", "),
                    album = if type(entry.album) == "table" then named(entry.album.name) else "",
                    duration = if type(entry.duration) == "number" then math.ceil(entry.duration / 1000) else nil,
                })
            end
        end
        return found
    end,

    lyrics_fetch = function(id)
        local answer = get(LYRIC, { id = id, kv = "-1", lv = "-1", tv = "-1", yv = "-1", rv = "-1" })
        local function lyric(kind)
            local part = answer[kind]
            return type(part) == "table" and worded(part.lyric) or nil
        end
        local plain = lyric("lrc")
        if plain and marks_instrumental(plain) then
            return { instrumental = true }
        end
        local texts = {}
        -- The word-by-word lyrics are the song's lyrics where NetEase has them.
        local original
        local timed = lyric("yrc")
        if timed then
            local lines = {}
            for line in string.gmatch(timed, "[^\r\n]+") do
                local converted, text = word_timed(line)
                if converted and sung(text) then
                    table.insert(lines, converted)
                end
            end
            if #lines > 0 then
                original = table.concat(lines, "\n")
            end
        end
        if not original and plain then
            original = sung_lines(plain)
        end
        if worded(original) then
            table.insert(texts, { text = original })
        end
        local translation = lyric("tlyric")
        if translation then
            table.insert(texts, { role = "translation", language = "zh", text = sung_lines(translation) })
        end
        local reading = lyric("romalrc")
        if reading then
            table.insert(texts, { role = "pronunciation", text = sung_lines(reading) })
        end
        if #texts == 0 then
            return nil
        end
        return { texts = texts }
    end,
}
