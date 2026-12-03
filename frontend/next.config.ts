import type { NextConfig } from "next";

// The Docker image (Houston) needs a self-contained server; Vercel builds don't.
const standalone = process.env.NEXT_OUTPUT === "standalone";

const nextConfig: NextConfig = {
  output: standalone ? "standalone" : undefined,
  // The image is built once and copied into both amd64 and arm64 runtimes, so it
  // can't carry sharp's native binary. The app doesn't use next/image anyway.
  ...(standalone && { images: { unoptimized: true } }),
};

export default nextConfig;
