// downwind.pro: the landing page (conditions and riders), tides and the
// MagTag cards. rider.config.js is the per-rider site.
// See https://observablehq.com/framework/config for documentation.
export default {
  // The app’s title; used in the sidebar and webpage titles.
  title: "downwind.pro",

  // The pages and sections in the sidebar. If you don’t specify this option,
  // all pages will be listed in alphabetical order. Listing pages explicitly
  // lets you organize them into sections and have unlisted pages.
  // pages: [
  //   {
  //     name: "Examples",
  //     pages: [
  //       {name: "Dashboard", path: "/example-dashboard"},
  //       {name: "Report", path: "/example-report"}
  //     ]
  //   }
  // ],

  // Content to add to the head of the page, e.g. for a favicon:
  head: '<link rel="icon" href="observable.png" type="image/png" sizes="32x32">',

  // The path to the source root.
  root: "hub",
  output: "dist/hub",

  // Some additional configuration options and their defaults:
  // theme: "default", // try "light", "dark", "slate", etc.
  // Every viewer's own units (dwp #255): a quiet link in the footer, so it
  // takes no room above the page.
  // header: "", // what to show in the header (HTML)
  footer: '<a href="units.html" style="color: var(--theme-foreground-muted)">Units</a>',
  sidebar: false, // whether to show the sidebar
  // toc: true, // whether to show the table of contents
  pager: false, // whether to show previous & next links in the footer
  // output: "dist", // path to the output root for build
  // search: true, // activate search
  // linkify: true, // convert URLs in Markdown to links
  // typographer: false, // smart quotes and other typographic improvements
  // One buoy page per site (buoy/[site].md); buoy.md is the map of them
  // and sends old buoy.html?t= links to Pauwela's.
  dynamicPaths: ["/buoy/pauwela", "/buoy/waimea", "/buoy/barbers_point",
    "/buoy/mokapu", "/buoy/hilo", "/buoy/nw_hawaii", "/buoy/n_hawaii", "/buoy/sw_hawaii", "/buoy/se_hawaii"],

  preserveExtension: true, // keep .html in URLs (server has no extensionless routing)
  // preserveIndex: false, // drop /index from URLs
};
