type SpacechatRuntimeConfig = {
  spacetimedbUri?: string;
  spacetimedbDb?: string;
};

function clean(value: string | undefined): string | undefined {
  const next = value?.trim();
  return next ? next : undefined;
}

function browserOrigin(): string | undefined {
  if (typeof window === 'undefined') return undefined;
  return clean(window.location.origin);
}

export function getRuntimeConfig(): Required<SpacechatRuntimeConfig> {
  const runtime = window.__SPACECHAT_CONFIG__ ?? {};

  const spacetimedbUri =
    clean(runtime.spacetimedbUri) ??
    clean(import.meta.env.VITE_SPACETIMEDB_URI as string | undefined) ??
    browserOrigin();

  const spacetimedbDb =
    clean(runtime.spacetimedbDb) ??
    clean(import.meta.env.VITE_SPACETIMEDB_DB as string | undefined);

  return {
    spacetimedbUri: spacetimedbUri ?? '',
    spacetimedbDb: spacetimedbDb ?? ''
  };
}
