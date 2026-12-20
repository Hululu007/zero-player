import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../domain/legado_web_options.dart';
import '../book_html.dart';
import 'legado_codec_bridge.dart';
import 'legado_java_values.dart';
import 'legado_replay.dart';
import 'legado_script_budget.dart';
import 'legado_script_date.dart';
import 'legado_script_stub.dart'
    if (dart.library.ui) 'legado_script_flutter.dart'
    as engine;
import 'legado_script_text.dart';

Future<String> legadoHanTable(bool traditional) =>
    engine.legadoHanTable(traditional);

final class LegadoNeedsDocument implements Exception {
  const LegadoNeedsDocument(
    this.address, [
    this.mode = 'ajax',
    this.batch = const [],
  ]) : render = null;
  LegadoNeedsDocument.render(
    this.address,
    String html,
    String script,
    bool cacheFirst, {
    String sourceRegex = '',
    String overrideUrlRegex = '',
    int delayMs = 0,
  }) : mode = 'webView',
       batch = const [],
       render = (
         html: html,
         options: LegadoWebOptions(
           script,
           delayMs,
           sourceRegex: sourceRegex,
           overrideUrlRegex: overrideUrlRegex,
         ),

         cacheFirst: cacheFirst,
         id: sha256
             .convert(
               utf8.encode(
                 jsonEncode([
                   address,
                   html,
                   script,
                   cacheFirst,
                   sourceRegex,
                   overrideUrlRegex,
                   delayMs,
                 ]),
               ),
             )
             .toString(),
       );
  final ({String html, LegadoWebOptions options, bool cacheFirst, String id})?
  render;
  final List<String> batch;
  final String address, mode;
  bool get browser => mode == 'browser' || mode == 'awaitBrowser';
  String get key => render != null
      ? '\x00render:${render!.id}'
      : browser ||
            mode == 'head' ||
            mode == 'post' ||
            mode == 'get' ||
            mode == 'zip' ||
            mode == 'font'
      ? '\x00$mode:$address'
      : address;
  String get metadata => '\x00meta:$key';
  String get skipped => '\x00skipped:$address';
  static const listBudget = '\x00listBudget';
}

const _bridge =
    r'''
var __zpLegadoBindings, org;
const java = (() => {
  // Keep the native channel private. Only JSON values from the allow-listed
  // helpers cross it, even if a rule redefines JSON.stringify.
  const send = globalThis.sendMessage;
  delete globalThis.sendMessage;
  const stringify = JSON.stringify, parse = JSON.parse;
  const request = (method, ...args) => {
    const data = stringify([method, ...args]);
    if (!data || data.length > 3145728) throw new Error('Rule data too large');
    const response = send('legado', data);
    if (!response) throw new Error('Rule data unavailable');
    return parse(response);
  };
''' +
    legadoReplayBuiltins +
    r'''
  installReplay(()=>request('clock',''),()=>request('random',''));
  const store = Object.assign(Object.create(null),
    typeof __zpBindings === 'object' ? __zpBindings : {});
  const bookStore = typeof __zpBookBindings === 'object'
      ? Object.assign(Object.create(null),__zpBookBindings) : store;
  // A long value can be shared by thousands of chapter fields. Read it
  // once per runtime, and only export it again if the rule overwrites it.
  const installLazy = (values,scope) => {
    for (const key of Object.keys(values)) {
      if (values[key] !== null) continue;
      let cached;
      Object.defineProperty(values,key,{
        configurable:true,enumerable:false,
        get:()=>cached ??= request('largeBinding',key,scope),
        set:value=>Object.defineProperty(values,key,{
          value,writable:true,configurable:true,enumerable:true
        })
      });
    }
  };
  installLazy(store,0);
  if (bookStore !== store) installLazy(bookStore,1);
  __zpLegadoBindings = () => {
    const result = [];
    let remaining = 1048576;
    const collect = (values,scope) => {
      for (const [key,value] of Object.entries(values).slice(0,64)) {
        if (key.length > 128 || !['string','number','boolean'].includes(typeof value)) continue;
        const text = String(value);
        if (text.length > 4096 && typeof __zpLongValues === 'undefined') continue;
        if (text.length > 4096) remaining -= text.length;
        if (remaining < 0) throw new Error('Rule variables too large');
        result.push([key,text,scope]);
      }
    };
    collect(store,0);
    if (store !== bookStore) collect(bookStore,1);
    return result;
  };
  const bindVariables = (target,values) => {
    target.getVariable = key => values[key] ?? '';
    target.putVariable = (key,value) => {
      const existed = Object.prototype.hasOwnProperty.call(values,key);
      // Persist an empty override so clearing a value on one page does not
      // restore the chapter's original value on the following page.
      values[key] = value == null ? '' : String(value);
      return value != null || existed;
    };
  };
  bindVariables(book,bookStore);
  bindVariables(chapter,store);
  const original = Object.freeze({__zpCurrentRow:true});
  let current = original;
  const pageInput = typeof __zpPageInput !== 'undefined' ? result : undefined;
  let raw = pageInput;
  Object.defineProperty(globalThis, 'src', {
    get: () => raw === undefined ? (raw = revive(request('src','',null))) : raw,
    set: value => {raw=value;}, configurable:true
  });
  const dateText = (value, pattern='yyyy/MM/dd HH:mm', offset=null) =>
    request('dateText',String(pattern),[Number(value),offset]);
  const elements=new WeakMap();
  const list = (items, parent=null, offset=0) => {
    const unique = xs => list([...new Set(xs)]);
    const range = (start,end) => {
      if(!Number.isInteger(start)||!Number.isInteger(end)||start<0||end>items.length||start>end){
        throw new RangeError('List index out of bounds');
      }
    };
    const erase = (i,count) => {
      range(i,i+count);
      if(parent)parent(offset+i,count);
      items.splice(i,count);
    };
    const grouped = () => items.length > 1 && items.every(v=>elements.has(v));
    const collect = name => request('group',name,items.map(v=>elements.get(v).__zpElementId));
    const setter = (name,args) => {
      if(args.length){for(const v of items)v[name](args[0]);return items;}
      if(grouped())return collect(name);
      return items.map(v=>v[name]()).join(name==='text'?' ':'\n');
    };
    const values = xs => Object.defineProperty(list(xs),'toString',{
      value:()=>'['+xs.join(', ')+']'
    });
    Object.defineProperties(items, {
      get:{value:i => items[i]}, size:{value:() => items.length},
      first:{value:() => items[0]}, last:{value:() => items[items.length-1]},
      toArray:{value:() => items.slice()}, isEmpty:{value:() => !items.length},
      contains:{value:v=>items.includes(v)},
      subList:{value:(a,b)=>{range(a,b);return list(items.slice(a,b),erase,a);}},
      clear:{value:()=>{
        if(!parent)for(const item of items)if(elements.has(item))item.remove();
        erase(0,items.length);
      }},
      text:{value:(...args)=>setter('text',args)},
      eachText:{value:()=>values((grouped()?collect('eachText'):items.map(v=>v.text())).filter(t=>t.trim()))},
      eachAttr:{value:key=>values(grouped()?collect('attr:'+key):items.filter(v=>v.hasAttr(key)).map(v=>v.attr(key)))},
      attr:{value:key=>items.find(v=>v.hasAttr(key))?.attr(key) ?? ''},
      hasClass:{value:key=>items.some(v=>v.hasClass(key))},
      hasAttr:{value:key=>items.some(v=>v.hasAttr(key))},
      eq:{value:i=>list(i>=0 && i<items.length ? [items[i]] : [])},
      html:{value:(...args)=>setter('html',args)},
      outerHtml:{value:()=>grouped()?collect('outerHtml'):items.map(v=>v.outerHtml()).join('\n')},
      parents:{value:()=>unique(items.flatMap(v=>v.parents()))},
      select:{value:rule=>unique(items.flatMap(v=>v.select(rule)))},
      selectFirst:{value:rule=>items.select(rule).first()??null},
      not:{value:rule=>list(items.filter(v=>!v.is(rule)))},
      remove:{value:(...args)=>{
        if(!args.length){items.forEach(v=>v.remove());return items;}
        const index=Number.isInteger(args[0]);
        const i=index ? args[0] : items.indexOf(args[0]);
        if(!index && i<0)return false;
        range(i,i+1);
        const el=items[i];
        if(elements.has(el))el.remove();
        erase(i,1);
        return index?el:true;
      }}
    });
    if(items.length && items.every(v=>elements.has(v))){
      Object.defineProperty(items,'toString',{value:items.outerHtml});
    }
    return items;
  };
  book.getKindList = () => list([book.wordCount,...String(book.kind ?? '').split(/[,\n]/)]
    .filter(v=>v && v.trim()));
  if (typeof __zpBookState === 'string') {
    // Keep this value out of per-chapter bindings and exported snapshots.
    let custom = __zpBookState;
    Object.defineProperty(bookStore, 'custom', {
      enumerable:false,
      get:()=>custom,
      set:value=>{
        const next=String(value ?? '');
        request('bookState','custom',next);
        custom=next;
      }
    });
    Object.defineProperty(book,'customIntro',{
      get:()=>request('bookState','readIntro',null),
      set:value=>request('bookState','intro',value == null ? null : String(value))
    });
  }
  const inputOf = input => typeof input === 'boolean' || input == null ? current : input;
  // Some catalog scripts use both Java list access and JSON.parse on the
  // same rows. Serialize on coercion so edits and empty lists survive.
  const jsonRows = rows => Object.defineProperty(list(rows),'toString',{
    value:function(){return stringify(this);}
  });
  const getElements = (rule, input=current) => {
    const rows = request('elements',String(rule),inputOf(input));
    return Array.isArray(rows) ? revive(rows) : jsonRows(rows.__zpJsonRows);
  };
  const node = (input, key) => request('node', key, input);
  const handles = new Map();
  function revive(value) {
    if (Array.isArray(value)) return list(value.map(v=>element(v)));
    return element(value);
  }
  // All wrappers share the same methods. A large TOC used to allocate
  // dozens of closures per link before the first chapter was even read.
  const read = (obj,key) => node(elements.get(obj),key);
  function content(obj,name,args) {
    if (!args.length) return read(obj,name);
    request('editNode',name,[elements.get(obj),String(args[0]??'')]);
    return obj;
  }
  const elementMethods = Object.freeze({
    __proto__:String.prototype,
    toJSON(){return elements.get(this)},
    toString(){return this.outerHtml()}, valueOf(){return this.outerHtml()},
    outerHtml(){return read(this,'outerHtml')},
    get length(){return this.outerHtml().length},
    text(...args){return content(this,'text',args)},
    ownText(){return read(this,'ownText')},
    html(...args){return content(this,'html',args)},
    wholeText(){return read(this,'wholeText')},
    wholeOwnText(){return read(this,'wholeOwnText')},
    getWholeText(){return this.wholeText()},
    textNodes(){return revive(read(this,'textNodes'))},
    attr(name){return read(this,'attr:'+name)},
    id(){return this.attr('id')},
    className(){return this.attr('class')}, tagName(){return read(this,'tag')},
    hasClass(name){return this.className().split(/\s+/).includes(String(name))},
    hasAttr(name){return read(this,'has:'+name)},
    getElementsByClass(name){return getElements('class.'+name,elements.get(this))},
    getElementsByTag(name){return getElements('tag.'+name,elements.get(this))},
    getElementById(name){return getElements('id.'+name,elements.get(this)).first() ?? null},
    parents(){return revive(read(this,'parents'))}, body(){return revive(read(this,'body'))},
    head(){return revive(read(this,'head'))}, title(){return read(this,'title')},
    parent(){return revive(read(this,'parent'))}, parentNode(){return this.parent()},
    nextElementSibling(){return revive(read(this,'next'))},
    previousElementSibling(){return revive(read(this,'prev'))},
    children(){return revive(read(this,'children'))}, child(i){return this.children()[i]},
    select(rule){
      const ids=request('select',String(rule),elements.get(this));
      return list(ids.map(id=>handles.get(id) ?? element({__zpElementId:id})));
    },
    selectFirst(rule){return this.select(rule).first()??null},
    is(rule){return read(this,'is:'+rule)},
    remove(){read(this,'remove');return this}
  });
  function element(v) {
    if (!v || typeof v !== 'object' || !Number.isInteger(v.__zpElementId) ||
        Object.keys(v).length !== 1) return v;
    const id = v.__zpElementId;
    if (handles.has(id)) return handles.get(id);
    const obj = Object.freeze(Object.create(elementMethods));
    elements.set(obj,v);
    handles.set(id,obj);
    return obj;
  }
  // Plain HTML strings can also be returned by a preceding rule.
  Object.defineProperties(String.prototype,{
    attr:{value:function(name){return node(String(this),'attr:'+name)}},
    text:{value:function(){return node(String(this),'text')}},
    ownText:{value:function(){return node(String(this),'ownText')}},
    html:{value:function(){return node(String(this),'html')}},
    outerHtml:{value:function(){return String(this)}},
    select:{value:function(rule){return getElements(rule,String(this))}},
    selectFirst:{value:function(rule){return this.select(rule).first()}}
  });
  result = typeof __zpJsonRows !== 'undefined' && __zpJsonRows === true && Array.isArray(result)
    ? jsonRows(result) : revive(result);
  const batch = typeof __zpBatch !== 'undefined' && __zpBatch === true && Array.isArray(result);
  let cacheContent;
  if (batch) {
    // Only batch scripts receive this binding. Ordinary catalog scripts
    // commonly declare their own lexical "chapters" variable.
    const chapters = globalThis.chapters = result;
    const members = new Map();
    chapters.forEach((item, i) => {
      members.set(item,i);
      item.getTitle=()=>item.title;
      item.getUrl=()=>item.url;
      item.getAbsoluteURL=()=>item.absoluteUrl;
      item.getIndex=()=>item.index;
      item.getTag=()=>item.tag;
      item.getVariable=key=>item.variables[key] ?? '';
    });
    chapter=chapters.first();
    cacheContent=(target,body)=>{
      if (typeof body !== 'string') return false;
      const id=members.has(target) ? 'row:'+members.get(target)
          : typeof target==='string' ? 'url:'+target : '';
      return !!id && request('cacheContent',id,body);
    };
  }
  org = {jsoup:{Jsoup:{parse:html=>revive(
    pageInput !== undefined && html === pageInput
      ? request('parsePage','',null) : request('parse',String(html),null))}}};
  globalThis.importClass = type => {
    if(type!==org.jsoup.Jsoup)throw new TypeError('Unsupported class');
    globalThis.Jsoup=type;
  };
  const connection = (url, mode, headers, body) => {
    if (typeof headers === 'string') headers = headers.trim() ? parse(headers) : {};
    const address = mode === 'post'
      ? String(url)+','+stringify({method:'POST',body,headers:headers||{}})
      : headers && Object.keys(headers).length
      ? String(url)+','+stringify({headers}) : String(url);
    const data = request('response', address, mode);
    const meta = () => {
      if (!data.headers) throw new Error('Response details unavailable');
      return data;
    };
    const header = name => {
      const nameLower = String(name).toLowerCase();
      return Object.prototype.hasOwnProperty.call(meta().headers,nameLower) ? data.headers[nameLower] : null;
    };
    // Jsoup's Response.headers() is a string map. Keep OkHttp-style
    // get(name) available for connect(), without exposing transport headers.
    const headerMap = () => {
      const entries = Object.create(null);
      Object.defineProperty(entries,'get',{value:header});
      for (const name of Object.keys(meta().headers)) {
        entries[name] = header(name);
        const title = name.replace(/(^|-)[a-z]/g, part=>part.toUpperCase());
        Object.defineProperty(entries,title,{value:entries[name]});
      }
      return Object.freeze(entries);
    };
    const code = () => meta().status;
    const finalUrl = () => meta().url;
    const raw = Object.freeze({
      request: () => Object.freeze({url:finalUrl}),
      code, header, headers:headerMap,
      isSuccessful:()=>code() >= 200 && code() < 300
    });
    return Object.freeze({...raw, raw:()=>raw, statusCode:code, url:finalUrl,
      body:()=>data.body, toString:()=>data.body, contentType:()=>header('content-type')});
  };
  const fontIds = new WeakMap();
  const queryTTF = (data, useCache=true) => {
    if (data == null) return null;
    const id=request('ttf','open',[ArrayBuffer.isView(data)?Array.from(data):data,!!useCache]);
    if (id == null) return null;
    const call=(op,v)=>request('ttf',op,[id,v]);
    const font=Object.freeze({
      getGlyfIdByUnicode:code=>call('glyph',code),
      getGlyfByUnicode:code=>call('shape',code),
      getGlyfById:index=>call('byId',index),
      getUnicodeByGlyf:shape=>call('unicode',shape),
      isBlankUnicode:code=>call('blank',code)
    });
    fontIds.set(font,id);
    return font;
  };
  return Object.freeze({
    queryTTF,queryBase64TTF:queryTTF,
    replaceFont:(text,from,to,filter=false)=>
      fontIds.has(from) && fontIds.has(to) ?
        request('ttf','replace',[fontIds.get(from),fontIds.get(to),String(text),!!filter]) : text,
    ...(''' +
    legadoCodecBridge +
    r'''),
    // Match the isolated page renderer without exposing a device identity.
    getWebViewUA: () => 'Mozilla/5.0',
    ...(batch ? {cacheContent} : {}),
    refreshExplore: ()=>request('explore','refresh',null),
    saveExplore: value=>request('explore','save',value),
    cache: Object.freeze({
      get: (key,onlyDisk=false) => request('cache','get',[String(key),!!onlyDisk]),
      getInt: key=>request('cache','getInt',[String(key)]),
      getLong: key=>request('cache','getLong',[String(key)]),
      getFloat: key=>request('cache','getFloat',[String(key)]),
      getDouble: key=>request('cache','getDouble',[String(key)]),
      put: (key,value,seconds=0)=>{request('cache','put',[String(key),String(value),Number(seconds)]);},
      getFromMemory: key=>request('cache','getFromMemory',[String(key)]),
      putMemory: (key,value)=>{request('cache','putMemory',[String(key),value,0]);},
      deleteMemory: key=>{request('cache','deleteMemory',[String(key)]);},
      getFile: key=>request('cache','getFile',[String(key)]),
      putFile: (key,value,seconds=0)=>{request('cache','putFile',[String(key),String(value),Number(seconds)]);},
      delete: key=>{request('cache','delete',[String(key)]);}
    }),
    removeCookie: url => request('cookieReset',String(url),null),
    sourceRate: value => {
      if(typeof value==='string'||Number.isInteger(value)) request('sourceRate',String(value),null);
    },
    sourceRead: () => request('sourceRead','',null),
    sourceWrite: value => request('sourceWrite',value == null ? '' : String(value),null),
    ajaxAll: urls => {
      const links = Array.from(urls,String);
      request('prepareAll','',links);
      return list(links.map(url=>connection(url,'connect')));
    },
    connect: (url,headers) => connection(url,'connect',headers),
    head: (url,headers) => connection(url,'head',headers),
    post: (url,body,headers={}) => connection(url,'post',headers,body),
    startBrowser: (url,title,html=null) => {
      request('browser',String(url),html == null);
    },
    startBrowserAwait: (url,title,refetch=true,html=null) => {
      const data = request('awaitBrowser',String(url),html == null && refetch === true);
      return Object.freeze({body:()=>data.body, url:()=>data.url, toString:()=>data.body});
    },
    webView: (html,url,js,cacheFirst=false) =>
      request('webView',String(url??''),[String(html??''),String(js??''),!!cacheFirst]),
    webViewGetSource: (html,url,js,pattern,cacheFirst=false,delay=0) =>
      request('webViewGetSource',String(url??''),[String(html??''),String(js??''),!!cacheFirst,
        String(pattern??''),Number(delay)]),
    webViewGetOverrideUrl: (html,url,js,pattern,cacheFirst=false,delay=0) =>
      request('webViewGetOverrideUrl',String(url??''),[String(html??''),String(js??''),!!cacheFirst,
        String(pattern??''),Number(delay)]),
    ajax: url => request('ajax', String(Array.isArray(url) ? url[0] : url)),
    getZipStringContent: (url,path,charset='') =>
      request('zip',String(url),[String(path),String(charset),false]),
    getZipByteArrayContent: (url,path) =>
      request('zip',String(url),[String(path),'',true]),
    getString: (rule, input, isUrl=false) =>
      request(isUrl ? 'stringUrl' : input === false ? 'stringRaw' : 'string',
        String(rule ?? ''), inputOf(input)),
    getStringList: (rule, input, isUrl=false) =>
      list(request(isUrl ? 'listUrl' : 'list', String(rule ?? ''), inputOf(input))),
    getElements,
    getElement: (rule,input=current) =>
      revive(request('element',String(rule ?? ''),inputOf(input))),
    setContent: value => {current=value;return java;},
    getContent: () => current === original ? revive(request('row','',null)) : current,
    getSource: () => source,
    reGetBook: () => {
      const hit = request('reGetBook','',null);
      if (hit) {
        Object.assign(book,hit.fields);
        Object.assign(store,hit.variables);
      }
    },
    // The caller refreshes the detail page when opening the catalog.
    refreshTocUrl: () => '',
    timeFormat: dateText,
    timeFormatUTC: (value,pattern,offset=0) =>
      dateText(value,pattern,Number(offset)),
    toNumChapter: text => text == null ? null : request('number',String(text)),
    t2s: text => request('t2s',String(text),null),
    s2t: text => request('s2t',String(text),null),
    encodeURI: (text,charset='utf-8') => request('encode',String(text),charset),
    decodeURI: (text,charset='utf-8') => request('decode',String(text),charset),
    strToBytes: (text,charset='utf-8') => request('strToBytes',String(text),charset),
    bytesToStr: (bytes,charset='utf-8') => request('bytesToStr',String(charset),Array.from(bytes)),
    htmlFormat: text => request('plainText',String(text)),
    md5Encode16: value => request('md5',String(value)).slice(8,24),
    hexEncode: value => request('hexEncode',String(value)),
    sha1Encode: value => request('sha1',String(value)),
    sha256Encode: value => request('sha256',String(value)),
    base64Encode: (value,flags=2) => request('base64Encode',String(value),flags),
    base64Decode: (value,charset=0) => request('base64Decode',String(value),charset),
    base64DecodeToByteArray: value => value == null || !String(value).trim()
      ? null : request('base64Bytes',String(value)),
    hexDecodeToByteArray: value => request('hexBytes',String(value)),
    hexEncodeToString: value => request('hexEncode',String(value)),
    hexDecodeToString: value => request('hexDecode', String(value)),
    md5Encode: value => request('md5', String(value)),
    // String.match returns an array, while AnalyzeRule.put stores text.
    put: (key, value) => (store[key] = Array.isArray(value) ? String(value) : value ?? ''),
    get: (key,...args) => {
      if (!args.length) {
        if (key === 'bookName' && book.name) return book.name;
        if (key === 'title' && chapter.title) return chapter.title;
        const own = store[key];
        return own == null || own === '' ? bookStore[key] ?? '' : own;
      }
      return connection(key,'get',args[0]);
    },
    // Some rules end with java.log(result). Preserve the value without
    // publishing source data to application logs.
    log: value => value, logType: () => {}, toast: () => {}, longToast: () => {},
  });
})();
// No shared browser cookies are attached to source requests.
const cookie = Object.freeze({removeCookie: java.removeCookie});
source.key = source.bookSourceUrl;
const cache = java.cache;
const infoMap = typeof __zpInfo === 'object'
  ? Object.defineProperty(Object.assign(Object.create(null),__zpInfo),'save',
      {value:()=>java.saveExplore(infoMap),enumerable:false})
  : undefined;
source.refreshExplore = java.refreshExplore;
source.getVariable = java.sourceRead;
source.setVariable = java.sourceWrite;
source.putConcurrent = java.sourceRate;
source.getKey = () => source.bookSourceUrl;
source.getTag = () => source.bookSourceName;
source.putVariable = java.put;
book.getBookUrl = () => book.bookUrl;
book.getTocUrl = () => book.tocUrl;
book.getKind = () => book.kind;
book.getIntro = () => book.intro;
book.getCustomIntro = () => book.customIntro ?? null;
book.setCustomIntro = value => { book.customIntro = value; };
book.upCustomIntro = () => { book.customIntro = book.intro; };
book.getDisplayIntro = () => book.customIntro || book.intro;
book.putCustomVariable = value => { book.putVariable('custom', value ?? ''); };
book.getCustomVariable = () => book.getVariable('custom');
book.getWordCount = () => book.wordCount;
book.getCoverUrl = () => book.coverUrl;
book.getLatestChapterTitle = () => book.latestChapterTitle;
book.setReverseToc = value => java.put('book.reverseToc',value === true || value === 1 || value === 'true' ? '1' : '0');
book.getReverseToc = () => java.get('book.reverseToc') === '1';
chapter.getTitle = () => chapter.title;
chapter.getUrl = () => chapter.url;
chapter.getAbsoluteURL = () => chapter.url;
chapter.getTag = () => chapter.tag;
chapter.getIndex = () => chapter.index;
book.getName = () => book.name;
book.getAuthor = () => book.author;
book.getDurChapterTitle = () => book.durChapterTitle;
book.getDurChapterIndex = () => book.durChapterIndex;
''';

// A parser owns at most a chapter and a book scope. Long values are for
// the current document only. legadoVariables still filters all snapshots.
const legadoScopeLimit = 512 * 1024;

void setLegadoVariable(Map<String, String> scope, String key, String value) {
  if (value.length > 4096) {
    var remaining = legadoScopeLimit - value.length;
    for (final entry in scope.entries) {
      if (entry.key != key && entry.value.length > 4096) {
        remaining -= entry.value.length;
      }
    }
    if (remaining < 0) throw const FormatException('Legado 临时变量过长');
  }
  scope[key] = value;
}

Object? runLegadoScript(
  String script, {
  required String library,
  required LegadoReplay replay,
  bool javaValues = false,
  required Map<String, String> bindings,
  required bool allowLongValues,
  Map<String, String>? bookBindings,
  required Map<String, Object?> context,
  required Map<String, String> documents,
  required Object? Function(String method, String rule, Object? input) select,
}) {
  final budget = LegadoScriptBudget();
  // Check before building the JavaScript setup string, including initial DOM
  // values and source metadata supplied as context.
  Map<String, String?> expose(Map<String, String> values) => values.map(
    (key, value) => MapEntry(key, value.length > 4096 ? null : value),
  );
  final setup = {
    ...context,
    '__zpBindings': expose(bindings),
    if (bookBindings != null) '__zpBookBindings': expose(bookBindings),
    if (allowLongValues) '__zpLongValues': true,
  };
  LegadoScriptBudget().chargeJson(setup);
  final variables = setup.entries
      .map((item) => 'var ${item.key} = ${jsonEncode(item.value)};')
      .join('\n');
  // A selector must not replay earlier script side effects for every node.
  // Network misses are still handled outside the isolate by LegadoBookClient.
  Object? failure;
  var calls = 0;
  String handle(Object? request) {
    if (failure != null) return '';
    try {
      if (++calls > 4096 ||
          request is! List ||
          request.length < 2 ||
          request.length > 3 ||
          request[0] is! String ||
          request[1] is! String) {
        throw const FormatException('Legado 脚本辅助调用超过限制或参数无效');
      }
      // Charge an in-memory page clone just like the full parse request.
      final data = request[0] == 'parsePage'
          ? ['parse', context['result'], null]
          : request;
      if (budget.chargeJson(data) > 3 * 1024 * 1024) {
        throw const FormatException('Legado 脚本辅助数据超过限制');
      }
      final result = switch (request[0]) {
        'largeBinding' when allowLongValues && request.length == 3 =>
          (request[2] == 1 ? bookBindings : bindings)?[request[1]] ?? '',
        'sourceRate' => replay.putConcurrent(request[1]),
        'clock' => replay.now(),
        'random' => replay.random(),
        _ => _result(request[0], request[1], request, documents, select),
      };
      budget.chargeJson(result);
      return jsonEncode(result);
    } on Object catch (error) {
      // Never unwind through a native callback. A JS try/catch cannot bypass
      // the document guard, size budget or selector restrictions.
      failure = error;
      return '';
    }
  }

  final evaluation = engine.evaluateLegadoScript(
    variables,
    '$library\n$script',
    handle,
    bridge: javaValues ? '$_bridge\n$legadoJavaValues' : _bridge,
  );
  final error = failure;
  if (error != null) throw error;
  if (evaluation.failed) {
    throw const FormatException('Legado 脚本接口不兼容或超过执行限制');
  }
  if (evaluation.bindings.isNotEmpty) {
    budget.chargeJson(evaluation.bindings);
    for (final pair in evaluation.bindings.take(128).whereType<List>()) {
      if (pair.length != 3) continue;
      final target = pair[2] == 1 ? bookBindings : bindings;
      if (target != null &&
          pair[0] is String &&
          pair[1] is String &&
          (pair[0] as String).length <= 128 &&
          (allowLongValues || (pair[1] as String).length <= 4096) &&
          (target.length < 64 || target.containsKey(pair[0]))) {
        setLegadoVariable(target, pair[0] as String, pair[1] as String);
      }
    }
  }
  return evaluation.value;
}

Object? _result(
  String method,
  String value,
  List request,
  Map<String, String> documents,
  Object? Function(String, String, Object?) select,
) {
  if ((method == 'ajax' || method == 'response') && value.contains('\x00')) {
    throw const FormatException('脚本地址不能包含控制字符');
  }
  if (method == 'reGetBook') {
    final hit = documents['\x00lookup'];
    if (hit == null) throw const FormatException('只能在目录更新脚本中找回书籍地址');
    if (hit == 'off') return null;
    if (hit == 'pending') throw const LegadoNeedsDocument('', 'reGetBook');
    return jsonDecode(hit);
  }
  if (method == 'browser' || method == 'awaitBrowser') {
    if (request.length != 3 ||
        request[2] != true ||
        value.length > 2048 ||
        value.contains('\x00')) {
      throw const FormatException('仅支持打开本站网页，无法读取浏览器内容');
    }
    final pending = LegadoNeedsDocument(value, method);
    final saved = documents[pending.key];
    if (saved == null) throw pending;
    return method == 'browser' ? null : jsonDecode(saved);
  }
  if (method == 'webView' ||
      method == 'webViewGetSource' ||
      method == 'webViewGetOverrideUrl') {
    if (request case [
      _,
      _,
      [String html, String script, bool cache, ...final match],
    ]) {
      String pattern = '';
      int delay = 0;
      if (method != 'webView') {
        if (match case [String expression, int ms]
            when expression.length <= 4096 &&
                expression.trim().isNotEmpty &&
                !expression.contains('\x00') &&
                ms >= 0 &&
                ms <= 10000) {
          pattern = expression;
          delay = ms;
        } else {
          throw const FormatException('网页地址匹配规则或等待时间无效');
        }
      } else if (match.isNotEmpty) {
        throw const FormatException('页面解析参数格式无效');
      }
      if (value.length > 2048 ||
          value.contains('\x00') ||
          html.length > 2 * 1024 * 1024 ||
          html.contains('\x00') ||
          script.length > 16384 ||
          script.contains('\x00') ||
          (value.trim().isEmpty && html.isEmpty)) {
        throw const FormatException('页面解析参数无效或过长');
      }
      final pending = LegadoNeedsDocument.render(
        value.trim(),
        html,
        script.trim(),
        cache,
        sourceRegex: method == 'webViewGetSource' ? pattern : '',
        overrideUrlRegex: method == 'webViewGetOverrideUrl' ? pattern : '',
        delayMs: delay,
      );
      return documents[pending.key] ?? (throw pending);
    }
    throw const FormatException('页面解析参数格式无效');
  }
  if (method == 'prepareAll' && request.length == 3) {
    final links = request[2];
    if (links is! List ||
        links.length > 20 ||
        links.any(
          (link) =>
              link is! String ||
              link.isEmpty ||
              link.length > 4096 ||
              link.contains('\x00'),
        )) {
      throw const FormatException('脚本批量请求地址无效或超过 20 个');
    }
    final missing = links
        .cast<String>()
        .where((url) => !documents.containsKey(url))
        .toSet();
    if (missing.isNotEmpty) {
      throw LegadoNeedsDocument(missing.first, 'batch', missing.toList());
    }
    return true;
  }
  if (method == 'response' &&
      request.length == 3 &&
      const {'get', 'head', 'connect', 'post'}.contains(request[2])) {
    final pending = LegadoNeedsDocument(value, request[2] as String);
    final meta = documents[pending.metadata];
    final body =
        documents[pending.key] ??
        (pending.mode == 'get' &&
                !documents.containsKey(LegadoNeedsDocument(value).metadata)
            ? documents[value]
            : null);
    if (body == null) throw pending;
    return {'body': body, if (meta != null) ...jsonDecode(meta) as Map};
  }
  return switch (method) {
    'ajax' => documents[value] ?? (throw LegadoNeedsDocument(value)),
    'ttf' ||
    'zip' ||
    'codec' ||
    'bookState' ||
    'explore' ||
    'cache' ||
    'cookieReset' ||
    'sourceRead' ||
    'sourceWrite' ||
    'cacheContent' ||
    't2s' ||
    's2t' ||
    'src' ||
    'row' ||
    'parse' ||
    'parsePage' ||
    'editNode' ||
    'group' ||
    'select' ||
    'node' ||
    'string' ||
    'stringRaw' ||
    'stringUrl' ||
    'list' ||
    'listUrl' ||
    'element' ||
    'elements' when request.length == 3 => select(method, value, request[2]),
    'dateText' when request.length == 3 => legadoDateText(value, request[2]),
    'plainText' => plainBookText(parseBookHtml(value)),
    'hexEncode' =>
      utf8.encode(value).map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
    'sha1' => sha1.convert(utf8.encode(value)).toString(),
    'sha256' => sha256.convert(utf8.encode(value)).toString(),
    'md5' => md5.convert(utf8.encode(value)).toString(),
    _ => legadoScriptText(
      method,
      value,
      request.length == 3 ? request[2] : null,
    ),
  };
}
