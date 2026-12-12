// zcre project website (Astro + Starlight).
//
// Deployed to Cloudflare Pages via the Cloudflare Git integration (no
// deployment workflow): Cloudflare watches the repository and rebuilds on
// every push. Configure the Pages project in the dashboard with root
// directory `website`, build command `pnpm run build`, and output directory
// `dist`, and set the `SITE` variable to the project's pages.dev domain.
// Cloudflare Pages serves the site at the domain root, so `base` stays `/`.
// Local defaults below are fine for `pnpm run dev`.
const site = process.env.SITE ?? 'https://zcre.pages.dev';
const base = process.env.BASE_PATH ?? '/';

const repoUrl = 'https://github.com/mtueih/zcre';

import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';

export default defineConfig({
  site,
  base,
  output: 'static',
  integrations: [
    starlight({
      title: 'zcre',
      description:
        'Comptime regular expressions for Zig — PCRE-flavoured syntax, byte-oriented matching, verified against PCRE2 and benchmarked against CTRE.',
      defaultLocale: 'root',
      locales: {
        root: { label: 'English', lang: 'en' },
        'zh-cn': { label: '简体中文', lang: 'zh-CN' },
      },
      // No logo and no favicon until the project has a release: the header falls
      // back to the site title as a plain lowercase wordmark.
      social: [
        { icon: 'github', label: 'GitHub', href: repoUrl },
      ],
      customCss: ['./src/styles/zcre.css'],
      editLink: {
        baseUrl: `${repoUrl}/edit/main/website/src/content`,
      },
      lastUpdated: true,
      // Slug items pick up each locale's page title automatically, so one
      // array serves both languages; per-locale ordering comes from the
      // docs directory layout.
      sidebar: [
        {
          label: 'Get started',
          items: [
            { slug: 'getting-started' },
            { slug: 'cookbook' },
          ],
        },
        {
          label: 'Reference',
          items: [
            { slug: 'syntax-overview' },
            { slug: 'syntax' },
            { slug: 'api' },
            { slug: 'compatibility' },
            { slug: 'differential-result' },
          ],
        },
        {
          label: 'Project',
          items: [
            { slug: 'comparison' },
            { slug: 'benchmarks' },
            { slug: 'contributing' },
          ],
        },
      ],
    }),
  ],
});
