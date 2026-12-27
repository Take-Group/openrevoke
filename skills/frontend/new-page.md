# Skill: New Page

A page is a thin file in `src/app/<route>/page.tsx`: `metadata`, URL parameters, one view. The view
is a client component in `src/components/<area>/<name>-view.tsx` and reads data through hooks.

## Steps

1. Create `src/app/<route>/page.tsx` as a server component. In Next.js 16 `params` and
   `searchParams` are promises:

   ```tsx
   // src/app/people/[id]/page.tsx, shortened
   export const metadata: Metadata = { title: "Person" };

   interface Props {
     params: Promise<{ id: string }>;
   }

   export default async function PersonPage({ params }: Props) {
     const { id } = await params;
     return <PersonDetailView id={id} />;
   }
   ```

2. Write the view from kit components ([ui-kit.md](ui-kit.md)). `common/query-state.tsx` draws
   loading and errors, so the panel has no `loading.tsx` or `error.tsx` files.
3. Add the navigation entry and the row in the "Pages" table:
   [pages.md](pages.md), "How to add a page".
4. A page that opens without a session also goes to `src/components/auth/routes.ts`
   ([auth.md](auth.md)).
