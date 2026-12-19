package series

import "testing"

func TestDetectCombinesSeasonsAndOrdersEpisodeNumbers(t *testing.T) {
	videos := map[string]Video{
		"first":   {ID: "first", Title: "Carnet & Boussole – Saison 1 – Épisode 2", Channel: "Studio"},
		"later":   {ID: "later", Title: "CARNET ET BOUSSOLE | S01E10 – La rivière", Channel: "Studio"},
		"season2": {ID: "season2", Title: "Carnet & Boussole | S02E01", Channel: "Studio"},
		"trailer": {ID: "trailer", Title: "Carnet et Boussole | Bande-annonce", Channel: "Studio"},
		"foreign": {ID: "foreign", Title: "Carnet et Boussole | Épisode 5", Channel: "Autre studio"},
		"format1": {ID: "format1", Title: "Les dunes | Chroniques du littoral | Télé Horizon", Channel: "Télé Horizon"},
		"format2": {ID: "format2", Title: "Les falaises | Chroniques du littoral | Télé Horizon", Channel: "Télé Horizon"},
	}
	got := Detect(videos, nil)
	if first, later, season2 := got["first"], got["later"], got["season2"]; first.SeriesID == "" ||
		first.SeriesID != later.SeriesID || first.SeriesID != season2.SeriesID ||
		first.Number != 2 || later.Number != 10 || season2.Season != 2 ||
		first.Position != 1 || later.Position != 2 || season2.Position != 3 {
		t.Fatalf("ordre des saisons et épisodes: %+v", got)
	}
	if got["trailer"].SeriesID != "" || got["foreign"].SeriesID != "" {
		t.Fatalf("vidéo indépendante intégrée dans la série: %+v", got)
	}
	if got["format1"].SeriesID == "" || got["format1"].SeriesID != got["format2"].SeriesID {
		t.Fatalf("format récurrent: %+v", got)
	}
}

func TestDetectKeepsEditionRestartsAndAttachesNearbyContinuation(t *testing.T) {
	const publisher = "studio"
	videos := map[string]Video{
		"old1": {ID: "old1", Title: "La grande traversée polaire ► Ép1 ► Le départ", Channel: publisher, ChannelID: publisher, PublishedAt: "2021-09-01"},
		"old2": {ID: "old2", Title: "La grande traversée polaire ► Ép2 ► Le refuge", Channel: publisher, ChannelID: publisher, PublishedAt: "2021-09-08"},
		"new1": {ID: "new1", Title: "La grande traversée polaire ► Ép1 ► La route", Channel: publisher, ChannelID: publisher, PublishedAt: "2026-09-01"},
		"new3": {ID: "new3", Title: "La grande traversée polaire ► Ép3 ► Le col", Channel: publisher, ChannelID: publisher, PublishedAt: "2026-09-08"},
		"new2": {ID: "new2", Title: "La grande traversée polaire – Route fermée – Ép2", Channel: publisher, ChannelID: publisher, PublishedAt: "2026-09-04"},
		"gap":  {ID: "gap", Title: "La grande traversée polaire – Chute de neige – Ép4", Channel: publisher, ChannelID: publisher, PublishedAt: "2023-01-02"},
	}
	got := Detect(videos, nil)
	if old, current := got["old1"].SeriesID, got["new1"].SeriesID; old == "" || current == "" || old == current ||
		got["old2"].SeriesID != old || got["new2"].SeriesID != current || got["new3"].SeriesID != current {
		t.Fatalf("éditions et continuité: %+v", got)
	}
	if got["new2"].Position != 2 || got["gap"].SeriesID != "" {
		t.Fatalf("le mauvais épisode a comblé le trou: %+v", got)
	}
}

func TestDetectCuratedSeasonsOnly(t *testing.T) {
	videos := map[string]Video{
		"a": {ID: "a", Title: "Le premier jour", Channel: "Studio Canal"},
		"b": {ID: "b", Title: "Un nouvel horizon", Channel: "Studio Canal"},
	}
	playlist := []PlaylistEntry{
		{Playlist: "playlist", Title: "Histoires du désert – Saison 2", Video: "a", Position: 0},
		{Playlist: "playlist", Title: "Histoires du désert – Saison 2", Video: "b", Position: 3},
	}
	got := Detect(videos, playlist)
	if a, b := got["a"], got["b"]; a.SeriesID == "" || a.SeriesID != b.SeriesID || a.Season != 2 || a.Number != 1 || b.Number != 4 {
		t.Fatalf("playlist de saison: %+v", got)
	}
	for i := range playlist {
		playlist[i].Title = "Les favoris de la chaîne"
	}
	if got := Detect(videos, playlist); len(got) != 0 {
		t.Fatalf("simple playlist convertie en série: %+v", got)
	}
}
