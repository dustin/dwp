# d3's UMD bundle, which web/lib/node-web.mjs (the bot's achievements.mjs,
# publish's app-json.mjs) loads in place of the npm:d3
# that the web code imports.
{ fetchurl }:
fetchurl {
  url = "https://cdn.jsdelivr.net/npm/d3@7.9.0/dist/d3.min.js";
  hash = "sha256-8glLv2FBs1lyLE/kVOtsSw8OQswQzHr5IfwVj864ZTk=";
}
