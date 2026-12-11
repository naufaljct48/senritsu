import { defineConfig } from 'vitepress'

const repo = 'https://github.com/naufaljct48/senritsu'
const siteUrl = 'https://naufaljct48.github.io/senritsu/'
const description =
  'A music player for YouTube Music and Spotify libraries, with synced lyrics, offline playback and audio-only streaming.'

export default defineConfig({
  base: '/senritsu/',
  lang: 'en-US',
  title: 'Senritsu',
  titleTemplate: ':title | Senritsu',
  description,
  cleanUrls: true,
  lastUpdated: false,

  head: [
    ['link', { rel: 'icon', type: 'image/png', href: '/senritsu/favicon.png' }],
    ['meta', { name: 'theme-color', content: '#141620' }],
    ['meta', { property: 'og:type', content: 'website' }],
    ['meta', { property: 'og:url', content: siteUrl }],
    ['meta', { property: 'og:title', content: 'Senritsu 旋律' }],
    ['meta', { property: 'og:description', content: description }],
    ['meta', { property: 'og:image', content: `${siteUrl}preview.png` }],
    ['meta', { name: 'twitter:card', content: 'summary_large_image' }],
    ['link', { rel: 'preconnect', href: 'https://fonts.googleapis.com' }],
    ['link', { rel: 'preconnect', href: 'https://fonts.gstatic.com', crossorigin: '' }],
    [
      'link',
      {
        rel: 'stylesheet',
        href: 'https://fonts.googleapis.com/css2?family=Shippori+Mincho:wght@500;700&family=Zen+Maru+Gothic:wght@400;500;700&display=swap',
      },
    ],
  ],

  themeConfig: {
    logo: '/logo.png',
    siteTitle: 'Senritsu 旋律',

    nav: [
      { text: 'Guide', link: '/guide/getting-started', activeMatch: '^/guide/(getting-started|troubleshooting)' },
      { text: 'FAQ', link: '/guide/faq' },
      { text: 'Download', link: `${repo}/releases/latest` },
    ],

    sidebar: {
      '/guide/': [
        {
          text: 'Guide',
          items: [
            { text: 'Getting started', link: '/guide/getting-started' },
            { text: 'Troubleshooting', link: '/guide/troubleshooting' },
            { text: 'FAQ', link: '/guide/faq' },
          ],
        },
      ],
    },

    socialLinks: [{ icon: 'github', link: repo }],

    search: { provider: 'local' },

    outline: 'deep',

    editLink: {
      pattern: `${repo}/edit/main/site/:path`,
      text: 'Edit this page on GitHub',
    },

    footer: {
      message: 'Released under the MIT License.',
      copyright: 'Unofficial project, not affiliated with Google, YouTube or Spotify.',
    },
  },
})
