-- Fonts that ship with Roblox Studio. Text only becomes a live TextLabel when
-- the design's exact family, weight and style exist here; anything else is
-- drawn as artwork, because a substituted font never matches the design.
--
-- ascent/descent are em fractions from each font's hhea table. Roblox sizes
-- text by line height (ascent + descent) while design tools size it by em.
local Fonts = {}

local FAMILIES = {
	accanthisadfstd = { file = "AccanthisADFStd", ascent = 0.918, descent = 0.25, weights = { 400 }, italics = {} },
	amaticsc = { file = "AmaticSC", ascent = 1.016, descent = 0.245, weights = { 400, 700 }, italics = {} },
	arimo = {
		file = "Arimo",
		ascent = 0.905,
		descent = 0.212,
		weights = { 400, 500, 600, 700 },
		italics = { 400, 500, 600, 700 },
	},
	balthazar = { file = "Balthazar", ascent = 0.796, descent = 0.222, weights = { 400 }, italics = {} },
	bangers = { file = "Bangers", ascent = 0.883, descent = 0.181, weights = { 400 }, italics = {} },
	builderextended = {
		file = "BuilderExtended",
		ascent = 0.98,
		descent = 0.28,
		weights = { 300, 400, 600, 700, 800 },
		italics = {},
	},
	buildermono = { file = "BuilderMono", ascent = 0.98, descent = 0.28, weights = { 300, 400, 700 }, italics = {} },
	buildersans = {
		file = "BuilderSans",
		ascent = 0.98,
		descent = 0.28,
		weights = { 100, 300, 400, 500, 600, 700, 800 },
		italics = {},
	},
	comicneueangular = { file = "ComicNeueAngular", ascent = 0.942, descent = 0.267, weights = { 400 }, italics = {} },
	creepster = { file = "Creepster", ascent = 0.951, descent = 0.218, weights = { 400 }, italics = {} },
	denkone = { file = "DenkOne", ascent = 1.034, descent = 0.216, weights = { 400 }, italics = {} },
	fondamento = { file = "Fondamento", ascent = 1.006, descent = 0.378, weights = { 400 }, italics = { 400 } },
	fredokaone = { file = "FredokaOne", ascent = 0.974, descent = 0.236, weights = { 400 }, italics = {} },
	grenzegotisch = {
		file = "GrenzeGotisch",
		ascent = 1.1,
		descent = 0.38,
		weights = { 100, 200, 300, 400, 500, 600, 700, 800, 900 },
		italics = {},
	},
	guru = { file = "Guru", ascent = 0.917, descent = 0.267, weights = { 400 }, italics = {} },
	highwaygothic = { file = "HighwayGothic", ascent = 0.865, descent = 0.242, weights = { 400 }, italics = {} },
	inconsolata = {
		file = "Inconsolata",
		ascent = 0.859,
		descent = 0.19,
		weights = { 200, 300, 400, 500, 600, 700, 800, 900 },
		italics = {},
	},
	indieflower = { file = "IndieFlower", ascent = 0.971, descent = 0.488, weights = { 400 }, italics = {} },
	josefinsans = {
		file = "JosefinSans",
		ascent = 0.75,
		descent = 0.25,
		weights = { 100, 200, 300, 400, 500, 600, 700 },
		italics = { 100, 200, 300, 400, 500, 600, 700 },
	},
	jura = { file = "Jura", ascent = 0.965, descent = 0.218, weights = { 300, 400, 500, 600, 700 }, italics = {} },
	kalam = { file = "Kalam", ascent = 1.063, descent = 0.531, weights = { 300, 400, 700 }, italics = {} },
	luckiestguy = { file = "LuckiestGuy", ascent = 0.703, descent = 0.297, weights = { 400 }, italics = {} },
	merriweather = {
		file = "Merriweather",
		ascent = 0.984,
		descent = 0.273,
		weights = { 300, 400, 700, 900 },
		italics = { 300, 400, 700, 900 },
	},
	michroma = { file = "Michroma", ascent = 1.156, descent = 0.266, weights = { 400 }, italics = {} },
	montserrat = {
		file = "Montserrat",
		ascent = 0.968,
		descent = 0.251,
		weights = { 100, 200, 300, 400, 500, 600, 700, 800, 900 },
		italics = { 100, 200, 300, 400, 500, 600, 700, 800, 900 },
	},
	nunito = {
		file = "Nunito",
		ascent = 1.011,
		descent = 0.353,
		weights = { 200, 300, 400, 600, 700, 800, 900 },
		italics = { 200, 300, 400, 600, 700, 800, 900 },
	},
	oswald = {
		file = "Oswald",
		ascent = 1.193,
		descent = 0.289,
		weights = { 200, 300, 400, 500, 600, 700 },
		italics = {},
	},
	patrickhand = { file = "PatrickHand", ascent = 1.042, descent = 0.312, weights = { 400 }, italics = {} },
	permanentmarker = { file = "PermanentMarker", ascent = 1.109, descent = 0.317, weights = { 400 }, italics = {} },
	pressstart2p = { file = "PressStart2P", ascent = 0.839, descent = 0.186, weights = { 400 }, italics = {} },
	roboto = {
		file = "Roboto",
		ascent = 0.928,
		descent = 0.244,
		weights = { 100, 300, 400, 500, 700, 900 },
		italics = { 100, 300, 400, 500, 700, 900 },
	},
	robotocondensed = {
		file = "RobotoCondensed",
		ascent = 0.928,
		descent = 0.244,
		weights = { 300, 400, 700 },
		italics = { 300, 400, 700 },
	},
	robotomono = {
		file = "RobotoMono",
		ascent = 1.048,
		descent = 0.271,
		weights = { 100, 200, 300, 400, 500, 600, 700 },
		italics = { 100, 200, 300, 400, 500, 600, 700 },
	},
	romanantique = { file = "RomanAntique", ascent = 0.859, descent = 0.19, weights = { 400 }, italics = {} },
	sarpanch = {
		file = "Sarpanch",
		ascent = 1.05,
		descent = 0.35,
		weights = { 400, 500, 600, 700, 800, 900 },
		italics = {},
	},
	sourcesanspro = {
		file = "SourceSansPro",
		ascent = 0.984,
		descent = 0.273,
		weights = { 200, 300, 400, 600, 700, 900 },
		italics = { 200, 300, 400, 600, 700, 900 },
	},
	specialelite = { file = "SpecialElite", ascent = 0.703, descent = 0.297, weights = { 400 }, italics = {} },
	titilliumweb = {
		file = "TitilliumWeb",
		ascent = 1.133,
		descent = 0.388,
		weights = { 200, 300, 400, 600, 700, 900 },
		italics = { 200, 300, 400, 600, 700 },
	},
	ubuntu = {
		file = "Ubuntu",
		ascent = 0.932,
		descent = 0.189,
		weights = { 300, 400, 500, 700 },
		italics = { 300, 400, 500, 700 },
	},
	zekton = { file = "Zekton", ascent = 0.995, descent = 0.205, weights = { 400 }, italics = {} },
}

-- Arimo is metrically identical to Arial and Helvetica.
FAMILIES.arial = FAMILIES.arimo
FAMILIES.helvetica = FAMILIES.arimo

local STYLE_WEIGHTS = {
	{ "extralight", 200 },
	{ "ultralight", 200 },
	{ "semibold", 600 },
	{ "demibold", 600 },
	{ "extrabold", 800 },
	{ "ultrabold", 800 },
	{ "thin", 100 },
	{ "light", 300 },
	{ "medium", 500 },
	{ "black", 900 },
	{ "heavy", 900 },
	{ "bold", 700 },
}

local function normalize(value: string?): string
	return (string.gsub(string.lower(value or ""), "[^%w]", ""))
end

function Fonts.weightFromStyle(style: string?): number
	local key = normalize(style)
	for _, entry in STYLE_WEIGHTS do
		if string.find(key, entry[1], 1, true) then
			return entry[2]
		end
	end
	return 400
end

-- Returns { file, weight, italic, ascent, descent } or nil if not available.
function Fonts.match(family: string?, style: string?)
	local entry = FAMILIES[normalize(family)]
	if not entry then
		return nil
	end
	local weight = Fonts.weightFromStyle(style)
	local lower = string.lower(style or "")
	local italic = string.find(lower, "italic", 1, true) ~= nil or string.find(lower, "oblique", 1, true) ~= nil
	if not table.find(if italic then entry.italics else entry.weights, weight) then
		return nil
	end
	return {
		file = "rbxasset://fonts/families/" .. entry.file .. ".json",
		weight = weight,
		italic = italic,
		ascent = entry.ascent,
		descent = entry.descent,
	}
end

-- Splits "Montserrat-ExtraBold" or "RussoOne-Regular".
function Fonts.matchPostScript(name: string?)
	local family, style = string.match(name or "", "^([^%-]+)%-?(.*)$")
	family = string.gsub(family or "", "MT$", "")
	return Fonts.match(family, style)
end

return Fonts
