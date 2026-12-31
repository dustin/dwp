// The rider site, served for every <rider>.downwind.pro (the rider comes
// from the hostname, lib/components/data.js). hub.config.js is downwind.pro.
// See https://observablehq.com/framework/config for documentation.
export default {
  // The app’s title; used in the sidebar and webpage titles.
  title: "Downwinding Data",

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
  root: "rider",
  output: "dist/rider",

  // Some additional configuration options and their defaults:
  // theme: "default", // try "light", "dark", "slate", etc.
  // Every viewer's own units (dwp #255): one quiet link on every page.
  header: '<a href="units.html" style="margin-left: auto; font-weight: normal; font-size: 0.85rem; color: var(--theme-foreground-muted)">⚙ Units</a>',
  // One quiet link on every page, so "Sign in" can be found (dwp #97).
  footer: '<a href="signin.html" style="color: var(--theme-foreground-muted)">Sign in</a>',
  sidebar: false, // whether to show the sidebar
  // toc: true, // whether to show the table of contents
  pager: false, // whether to show previous & next links in the footer
  // output: "dist", // path to the output root for build
  // search: true, // activate search
  // linkify: true, // convert URLs in Markdown to links
  // typographer: false, // smart quotes and other typographic improvements
  preserveExtension: true, // keep .html in URLs (server has no extensionless routing)
  // preserveIndex: false, // drop /index from URLs
};
