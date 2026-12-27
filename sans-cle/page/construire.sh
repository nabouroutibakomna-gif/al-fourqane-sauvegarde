#!/usr/bin/env bash
# npm i esbuild age-encryption@0.4.0 @noble/hashes@2.5.1 @noble/curves@2.5.2 @scure/base@2.5.1 @scure/bip39, puis : bash construire.sh
set -euo pipefail
npx esbuild source.js --bundle --format=iife --global-name=Calcul --minify --target=es2022 --outfile=/tmp/calcul.js
python3 -c 's=open("modele.html").read();j=open("/tmp/calcul.js").read().replace("</script","<\\/script");open("code-de-fermeture.html","w").write(s.replace("/*CALCUL*/",j))'
