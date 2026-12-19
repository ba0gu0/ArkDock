import fs from "node:fs";

const entry = "dist/index.html";
const html = fs.readFileSync(entry, "utf8");
const assetTag = /<script\b[^>]*\bsrc=(["'])(?:\.\/)?assets\/app\.js\1[^>]*>\s*<\/script>/i;
const bodyEnd = /<\/body>/i;
if (!assetTag.test(html) || !bodyEnd.test(html)) {
  throw new Error("Cannot inline desktop entry: expected the Vite app.js tag and closing body");
}

// Keep the Vite-generated document (including resolved local favicon and startup assets).
// The desktop bundle still executes its IIFE inline after the body, as before.
const js = fs.readFileSync("dist/assets/app.js", "utf8").replace(/<\/script/gi, "<\\/script");
const app = `<script>
    function showStartupError(message) {
      const error = document.createElement("pre");
      error.style.cssText = "color:red;padding:20px";
      error.textContent = message;
      document.body.replaceChildren(error);
    }
    // Late UI errors must not replace an already running workspace.
    window.addEventListener("error", function (event) {
      if (document.querySelector(".arkdock-startup")) showStartupError(event.message);
    });
    try {
      ${js}
    } catch (error) {
      showStartupError("CATCH_ERR: " + String(error));
    }
  </script>`;
fs.writeFileSync(entry, html.replace(assetTag, "").replace(bodyEnd, () => `${app}\n</body>`));
