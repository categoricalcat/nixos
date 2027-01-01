# Canonical *arr application specs shared by services.nix, reconcile.nix,
# and host storage paths. Prowlarr and Bazarr stay explicit at their call sites.
let
  specs = {
    radarr = {
      apiVersion = "v3";
      itemEndpoint = "movie";
      libraryName = "movies";
      categoryField = "movieCategory";
      category = "radarr";
      unmonitorKey = "autoUnmonitorPreviouslyDownloadedMovies";
      extraRestartUnits = [ "bazarr.service" ];
      servarrHardening = false;
    };
    sonarr = {
      apiVersion = "v3";
      itemEndpoint = "series";
      libraryName = "tv";
      categoryField = "tvCategory";
      category = "tv-sonarr";
      unmonitorKey = "autoUnmonitorPreviouslyDownloadedEpisodes";
      extraRestartUnits = [ "bazarr.service" ];
      servarrHardening = false;
    };
    lidarr = {
      apiVersion = "v1";
      itemEndpoint = "artist";
      libraryName = "music";
      categoryField = "musicCategory";
      category = "music";
      unmonitorKey = "autoUnmonitorPreviouslyDownloadedTracks";
      extraRestartUnits = [ ];
      servarrHardening = true;
    };
    readarr = {
      apiVersion = "v1";
      itemEndpoint = "author";
      libraryName = "books";
      # Readarr inherited Lidarr's MusicCategory field name in QBittorrentSettings.
      categoryField = "musicCategory";
      category = "readarr";
      unmonitorKey = "autoUnmonitorPreviouslyDownloadedBooks";
      extraRestartUnits = [ ];
      servarrHardening = true;
    };
  };

  order = [
    "radarr"
    "sonarr"
    "lidarr"
    "readarr"
  ];
in
{
  inherit order specs;
  libraryNames = map (name: specs.${name}.libraryName) order;
}
