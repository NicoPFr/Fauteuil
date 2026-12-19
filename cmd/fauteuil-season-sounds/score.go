package main

type partial struct {
	ratio, amplitude, decay float64
}

type instrument struct {
	attack   float64
	vibrato  bool
	partials []partial
}

// Glass and bell use deliberately inharmonic partials.
var (
	glass = instrument{attack: .008, partials: []partial{{1, .9, 3.9}, {2.76, .21, 7}, {5.39, .08, 12}}}
	felt  = instrument{attack: .020, partials: []partial{{1, 1, 3.8}, {2.01, .29, 6}, {3.03, .09, 8}, {4.11, .05, 11}}}
	flute = instrument{attack: .12, vibrato: true, partials: []partial{{1, .95, 1.7}, {2, .21, 3}, {3, .12, 4}}}
	pluck = instrument{attack: .011, partials: []partial{{1, .92, 4.7}, {2, .34, 6}, {3, .21, 9}, {4, .11, 15}}}
	reed  = instrument{attack: .076, vibrato: true, partials: []partial{{1, .77, 2}, {2, .27, 3.3}, {3, .21, 4.1}, {5, .13, 5}}}
	bell  = instrument{attack: .007, partials: []partial{{1, 1, 3.5}, {2.15, .25, 6}, {3.51, .15, 10}, {6.2, .05, 16}}}
)

type note struct {
	onset      float64
	midiPitch  int
	instrument instrument
	level, pan float64
}

// A shared three-note gesture reappears in different keys, registers and
// orchestrations across the year. Onsets are in seconds and pan is in [-1, 1].
var scenes = []struct {
	name  string
	score []note
}{
	{"hiver", []note{
		{0, 67, glass, .65, -.3}, {.29, 74, glass, .51, .3},
		{.62, 79, flute, .44, .1}, {.64, 55, felt, .28, -.2},
	}},
	{"printemps", []note{
		{0, 66, flute, .77, -.2}, {.22, 71, flute, .65, .25},
		{.52, 75, flute, .56, .1}, {.03, 54, pluck, .31, -.5},
		{.56, 59, pluck, .31, .45},
	}},
	{"paques", []note{
		{0, 69, pluck, .77, -.38}, {.19, 76, pluck, .67, .39},
		{.40, 73, pluck, .65, -.2}, {.67, 81, bell, .46, .22},
		{.67, 57, felt, .27, -.3},
	}},
	{"ete", []note{
		{0, 60, pluck, .8, -.3}, {.16, 67, pluck, .66, .35},
		{.35, 72, pluck, .59, -.3}, {.58, 76, felt, .49, .24},
		{.62, 64, pluck, .32, .45}, {.70, 55, pluck, .3, -.35},
	}},
	{"musique", []note{
		{0, 55, pluck, .64, -.4}, {.13, 67, reed, .67, .18},
		{.31, 70, reed, .69, .16}, {.56, 74, reed, .54, .18},
		{.57, 58, felt, .26, -.35}, {.60, 65, felt, .3, -.42},
	}},
	{"automne", []note{
		{0, 57, felt, .85, -.29}, {.25, 64, felt, .58, .24},
		{.56, 69, felt, .59, .08}, {.58, 53, felt, .33, -.25},
		{.60, 60, felt, .34, .42},
	}},
	{"halloween", []note{
		{0, 54, pluck, .71, -.38}, {.21, 60, bell, .42, .3},
		{.45, 54, pluck, .78, -.15}, {.73, 63, glass, .51, .42},
		{.77, 48, felt, .29, -.4},
	}},
	{"noel", []note{
		{0, 72, bell, .77, -.27}, {.25, 76, bell, .65, .35},
		{.48, 79, bell, .60, -.16}, {.75, 84, bell, .49, .3},
		{.75, 60, felt, .25, -.28}, {.76, 67, felt, .28, .22},
	}},
	{"reveillon", []note{
		{0, 60, felt, .38, -.3}, {.22, 72, glass, .65, .35},
		{.38, 76, glass, .55, -.25}, {.55, 79, bell, .57, .3},
		{.81, 84, glass, .53, 0}, {.81, 67, reed, .28, -.4},
		{.82, 72, reed, .25, .4},
	}},
}
