import commonjs from "@rollup/plugin-commonjs";
import nodeResolve from "@rollup/plugin-node-resolve";
import typescript from "@rollup/plugin-typescript";

const isWatching = Boolean(process.env.ROLLUP_WATCH);

export default {
  input: "src/plugin.ts",
  output: {
    file: "com.acidscope.streamdeck.sdPlugin/bin/plugin.js",
    format: "es",
    sourcemap: true,
    banner: `// AcidScope Stream Deck Plugin bundle\n`,
  },
  external: ["bufferutil", "utf-8-validate"],
  plugins: [
    typescript({
      tsconfig: "./tsconfig.json",
      noEmitOnError: !isWatching,
      outputToFilesystem: true,
      compilerOptions: {
        noEmit: false,
        declaration: false,
        sourceMap: true,
      },
    }),
    nodeResolve({
      browser: false,
      exportConditions: ["node"],
      preferBuiltins: true,
    }),
    commonjs(),
  ],
  onwarn(warning, warn) {
    if (warning.code === "CIRCULAR_DEPENDENCY" && warning.message.includes("node_modules")) {
      return;
    }
    if (warning.code === "THIS_IS_UNDEFINED") {
      return;
    }
    warn(warning);
  },
};
