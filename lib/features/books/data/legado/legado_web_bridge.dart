import 'legado_replay.dart';
import 'legado_web_events.dart';
import 'legado_web_mutations.dart';
import 'legado_web_navigation.dart';
import 'legado_web_requests.dart';

// The only native channel in a page is a small, typed DOM bridge. In
// particular this environment does not install the rule author's java API.
const legadoPageBridge =
    r'''
const __zpPage = (()=>{
  const send = globalThis.sendMessage, stringify=JSON.stringify, parse=JSON.parse;
  delete globalThis.sendMessage;
  // Adjacent document.write calls form a single HTML stream. Flush before
  // a DOM read/mutation or a microtask checkpoint so new nodes are visible.
  let writes=[],writeCount=0,writeSize=0;
  const flushWrites=()=>{
    if(!writes.length)return;
    const html=writes.join('');
    writes=[];
    change(wrap(active??0),'write',html);
  };
  const write=html=>{
    if(++writeCount>4096 || (writeSize+=html.length)>2097152){
      call('writeLimit');
    }
    if(!writes.length)microtask(flushWrites);
    writes.push(html);
  };
  const call = (name,id=0,a=null,b=null) => {
    flushWrites();
    const data=stringify([name,id,a,b]);
    if(data.length>2097152) throw Error('Page operation too large');
    const reply=send('legado',data);
    if (!reply) throw Error('Page resource unavailable');
    return parse(reply);
  };
  const cache=new Map(), ids=new WeakMap(), events=new WeakMap();
  let active=null, ready='loading';
'''
    '$legadoPageEvents$legadoPageMutations'
    r'''
  const asList=xs=>Object.assign(xs,{item(i){return this[i]??null;}});
  const wrap=id=>{
    if (id==null) return null;
    if (cache.has(id)) return cache.get(id);
    const run=(action,a,b)=>change(el,action,a,b);
    const el={
      get nodeType(){return run('type');},get tagName(){return run('tag');},
      get nodeName(){return this.tagName??(id===0?'#document':'#text');},
      get parentNode(){return wrap(run('parent'));},
      get parentElement(){return this.parentNode?.nodeType===1?this.parentNode:null;},
      get ownerDocument(){return id===0?null:document;},
      get isConnected(){return run('attached');},
      get childElementCount(){return this.children.length;},
      get nodeValue(){return this.nodeType===3?this.textContent:null;},
      set nodeValue(v){if(this.nodeType===3)this.textContent=v;},
      get data(){return this.nodeValue;},set data(v){this.nodeValue=v;},
      contains(node){
        for(let n=node;ids.has(n);n=n.parentNode)if(n===this)return true;
        return false;
      },
      matches(selector){return run('matches',String(selector));},
      closest(selector){
        for(let n=this;n;n=n.parentElement)if(n.matches(selector))return n;
        return null;
      },
      get nextElementSibling(){return wrap(run('next'));},
      get previousElementSibling(){return wrap(run('previous'));},
      get children(){return asList(run('children',false).map(wrap));},
      get childNodes(){return asList(run('children',true).map(wrap));},
      get firstChild(){return this.childNodes[0]??null;},
      get lastChild(){return this.childNodes.at(-1)??null;},
      get firstElementChild(){return this.children[0]??null;},
      get lastElementChild(){return this.children.at(-1)??null;},
      get innerHTML(){return run('inner');},set innerHTML(v){run('putHtml',v==null?'':String(v));},
      get outerHTML(){return run('outer');},
      get textContent(){return run('text');},set textContent(v){run('putText',v==null?'':String(v));},
      get innerText(){return this.textContent;},set innerText(v){this.textContent=v;},
      get text(){return this.textContent;},set text(v){this.textContent=v;},
      getAttribute(k){return run('get',String(k).toLowerCase());},
      hasAttribute(k){return this.getAttribute(k)!==null;},
      setAttribute(k,v){run('set',String(k).toLowerCase(),String(v));},
      removeAttribute(k){run('set',String(k).toLowerCase());},
      querySelectorAll(s){return asList(run('find',String(s)).map(wrap));},
      querySelector(s){return this.querySelectorAll(s)[0]??null;},
      getElementsByClassName(s){return this.querySelectorAll('.'+String(s).trim().split(/\s+/).join('.'));},
      getElementsByTagName(s){return this.querySelectorAll(s);},
      appendChild(child){run('insert',ids.get(child));return child;},
      removeChild(child){if(child?.parentNode===this)child.remove();return child;},
      append(...args){for(const v of args)this.appendChild(ids.has(v)?v:document.createTextNode(v));},
      insertBefore(child,ref){run('insert',ids.get(child),ids.get(ref));return child;},
      insertAdjacentHTML(position,html){run('adjacent',String(position).toLowerCase(),String(html));},
      remove(){run('remove');},
      click(){pageClick(this);},
      addEventListener:listen,removeEventListener:off,dispatchEvent:dispatch,
      style:Object.create(null)
    };
    ids.set(el,id);
    cache.set(id,el);
    for (const prop of ['id','className','name','value','href','src','title','type','rel']) {
      if(id===0 && prop==='title')continue;
      const key=prop==='className'?'class':prop;
      Object.defineProperty(el,prop,{
        get(){
          const value=el.getAttribute(key)??'';
          return value && (key==='src'||key==='href')?run('resolve',value):value;
        },
        set(v){el.setAttribute(key,v);}
      });
    }
    const attr=key=>'data-'+String(key).replace(/[A-Z]/g,ch=>'-'+ch.toLowerCase());
    el.dataset=new Proxy(Object.create(null),{
      get:(_,k)=>el.getAttribute(attr(k))??undefined,
      set:(_,k,v)=>{el.setAttribute(attr(k),v);return true;}
    });
    const classes=()=>new Set(el.className.split(/\s+/).filter(Boolean));
    el.classList={
      contains:k=>classes().has(k),
      add(...ks){el.className=[...new Set([...classes(),...ks])].join(' ');},
      remove(...ks){el.className=[...classes()].filter(x=>!ks.includes(x)).join(' ');},
      toggle(k){if(this.contains(k)){this.remove(k);return false;}this.add(k);return true;}
    };
    return el;
  };
  const doc=wrap(0);
'''
    '$legadoPageNavigation'
    r'''
  Object.assign(doc,{
    getElementById:id=>wrap(call('id',0,String(id))),
    createElement:tag=>wrap(call('element',0,String(tag))),
    createTextNode:v=>wrap(call('textNode',0,String(v))),
    write:(...args)=>write(args.join('')),
    writeln:(...args)=>write(args.join('')+'\n'),
    location:loc,URL:loc.href,baseURI:loc.href,referrer:'',defaultView:globalThis
  });
  Object.defineProperties(doc,{
    currentScript:{get:()=>wrap(active)},
    documentElement:{get:()=>doc.querySelector('html')},
    head:{get:()=>doc.querySelector('head')},
    body:{get:()=>doc.querySelector('body')},
    title:{get:()=>doc.querySelector('title')?.textContent??'',
      set:v=>{const tag=doc.querySelector('title')??doc.head.appendChild(doc.createElement('title'));tag.textContent=v;}},
    readyState:{get:()=>ready},
    cookie:{get:()=>'',set:()=>{}}
  });

'''
    '$legadoPageRequests$legadoReplayBuiltins'
    r'''
  installReplay(()=>__zpEpoch+time,()=>call('random'));
  Object.defineProperties(performance,{
    now:{value:()=>time},timeOrigin:{value:__zpEpoch}
  });
  Object.assign(globalThis,{
    window:globalThis, self:globalThis,top:globalThis,parent:globalThis,
    console:{log:noop,warn:noop,error:noop,info:noop,debug:noop},
    Image:function(width,height){
      const image=doc.createElement('img');
      if(width!=null)image.setAttribute('width',width);
      if(height!=null)image.setAttribute('height',height);
      return image;
    },
    document:doc,location:loc,navigator:Object.freeze({language:'zh-CN',userAgent:'Mozilla/5.0'}),
    reportError:noop,queueMicrotask:microtask,MutationObserver:PageObserver,
    setTimeout:later,clearTimeout:clear,setInterval:every,clearInterval:clear,
    requestAnimationFrame:fn=>later(fn,16,time+16),cancelAnimationFrame:clear,
    addEventListener:listen.bind(globalThis),removeEventListener:off.bind(globalThis),
    dispatchEvent:dispatch.bind(globalThis),XMLHttpRequest:XHR,
    fetch:pageFetch,Request:PageRequest
  });
  setupNavigation();
  return Object.freeze({
    enter(id){active=id||null;},
    leave(){flushWrites();active=null;},
    loaded(id,success){
      active=null;
      const el=wrap(id);
      if(el)emit(el,success?'load':'error');
    },
    interactive(){ready='interactive';emit(doc,'readystatechange');},
    finish(){active=null;emit(doc,'DOMContentLoaded',true);},
    complete(){ready='complete';emit(doc,'readystatechange');emit(globalThis,'load');scheduleRefresh();},
    advance
  });
})();
''';
