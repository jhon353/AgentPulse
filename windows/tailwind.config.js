export default {
  content: ["./index.html", "./src/**/*.{ts,tsx}"],
  theme: {
    extend: {
      colors: {
        ink: "#1F2535",
        quiet: "#717B90",
        "tertiary-ink": "#8892A6",
        ocean: "#3978EC",
        jade: "#219D75",
        apricot: "#C77926",
        "shadow-ink": "#3F4972",
      },
      opacity: {
        6: "0.06",
        8: "0.08",
        12: "0.12",
        16: "0.16",
        18: "0.18",
        22: "0.22",
        92: "0.92",
        96: "0.96",
        98: "0.98",
      },
      fontFamily: {
        sans: [
          "Segoe UI Variable Text",
          "Segoe UI",
          "Microsoft YaHei UI",
          "PingFang SC",
          "system-ui",
          "-apple-system",
          "sans-serif",
        ],
      },
    },
  },
  plugins: [],
};
