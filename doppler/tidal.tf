# TIDAL's refresh token, in a project of its own, as Spotify's is
# (spotify.tf).
#
# api-kaianolevine-com's TIDAL sign-in writes the owner's refresh token and
# its sign-in date to Doppler with a service token, DOPPLER_TIDAL_WRITE_TOKEN.
# A service token reaches a whole config, so the two values live apart from
# the vault, in tidal / prd, and the write token is scoped to that config.
# Every reader references them here, from each of its configs.

locals {
  tidal = "tidal"

  # The names whose value is in tidal / prd rather than the vault are
  # local.tidal_names, in tidal_names.tf.json: JSON so the root can read
  # them too, and leave them out of every Lambda's SETTINGS_ALLOWLIST.

  # Each name held outside the vault, and the project that holds it, in prd.
  own_project = merge(
    { for name in local.spotify_names : name => local.spotify },
    { for name in local.tidal_names : name => local.tidal },
  )
}

resource "doppler_project" "tidal" {
  name        = local.tidal
  description = "The owner's TIDAL refresh token and its sign-in date, written by api-kaianolevine-com's TIDAL sign-in. Layout in mini-app-polis/infra doppler/."
}

resource "doppler_environment" "tidal" {
  project          = doppler_project.tidal.name
  slug             = "prd"
  name             = local.environments["prd"]
  personal_configs = false
}
