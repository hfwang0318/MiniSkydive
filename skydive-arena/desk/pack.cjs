// Rebuild the local spreadsheet iframe. No package manager is needed to play.
const fs = require('node:fs');
const gzip = require('node:zlib').gzipSync;
const result = require('esbuild').buildSync({
  entryPoints: ['sheet-entry.js'], bundle: true, minify: true,
  legalComments: 'eof', outfile: 'bundle.js', metafile: true, write: false
});
const read = name => fs.readFileSync(name,'utf8');
const parts = result.outputFiles.map(x => x.text);
const dirs = new Set(Object.keys(result.metafile.outputs['bundle.js'].inputs)
  .map(name => name.match(/^node_modules\/(?:@[^/]+\/)?[^/]+/)?.[0]).filter(Boolean));
let notice = '';
for (const dir of [...dirs].sort()) {
  const {name,version,license} = JSON.parse(read(dir+'/package.json'));
  const licenseFile = fs.readdirSync(dir).find(x=>/^licen[cs]e(\.|$)/i.test(x));
  let terms;
  if (licenseFile) terms=read(dir+'/'+licenseFile);
  else if (name==='franc-min') terms=read('franc-license.txt');
  else if (name==='@univerjs/protocol') terms=read('node_modules/@univerjs/core/LICENSE');
  else {
    const doc=read(dir+'/'+fs.readdirSync(dir).find(x=>/^readme.md$/i.test(x)));
    terms=doc.slice(doc.lastIndexOf('Copyright '));
    if(terms.length<100) throw Error('Check license: '+name);
  }
  notice += '\n'+name+' '+version+' '+license+'\n'+terms+'\n';
}
fs.writeFileSync('notices.txt',notice);
const source=JSON.stringify(parts);
fs.writeFileSync('sheet.js','window.DeskSheetGzip="'+gzip(source,{level:9}).toString('base64')+'";\n');
