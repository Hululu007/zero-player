// The only native channel in a page is a small, typed DOM bridge. In
// particular this environment does not install the rule author's java API.
const legadoPageBridge = r'''
const __zpPage = (()=>{
  const send = globalThis.sendMessage, stringify=JSON.stringify, parse=JSON.parse;
  delete globalThis.sendMessage;
  const call = (name,id=0,a=null,b=null) => {
    const data=stringify([name,id,a,b]);
    if(data.length>2097152) throw Error('Page operation too large');
    const reply=send('legado',data);
    if (!reply) throw Error('Page resource unavailable');
    return parse(reply);
  };
  const cache=new Map(), ids=new WeakMap(), events=new WeakMap();
  let active=null, ready='loading';
  const listen=function(name,fn) {
    if(typeof fn!=='function')return;
    if(!events.has(this))events.set(this,new Map());
    const map=events.get(this);
    if(!map.has(name))map.set(name,new Set());
    map.get(name).add(fn);
  };
  const off=function(name,fn){events.get(this)?.get(name)?.delete(fn);};
  const emit=(target,name)=>{
    const event={type:name,target,currentTarget:target,preventDefault(){},stopPropagation(){}};
    const list=[...(events.get(target)?.get(name) ?? []),target['on'+name]];
    for (const fn of list) {
      if(typeof fn==='function') {try{fn.call(target,event);}catch(_){}}
    }
  };
  const asList=xs=>Object.assign(xs,{item(i){return this[i]??null;}});
  const wrap=id=>{
    if (id==null) return null;
    if (cache.has(id)) return cache.get(id);
    const run=(action,a,b)=>call(action,id,a,b);
    const el={
      get nodeType(){return run('type');},get tagName(){return run('tag');},
      get nodeName(){return this.tagName??(id===0?'#document':'#text');},
      get parentNode(){return wrap(run('parent'));},
      get parentElement(){return this.parentNode?.nodeType===1?this.parentNode:null;},
      get ownerDocument(){return document;},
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
      click(){emit(this,'click');},
      addEventListener:listen,removeEventListener:off,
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
  const loc=Object.freeze({...__zpLocation,toString(){return this.href;}});
  Object.assign(doc,{
    getElementById:id=>wrap(call('id',0,String(id))),
    createElement:tag=>wrap(call('element',0,String(tag))),
    createTextNode:v=>wrap(call('textNode',0,String(v))),
    write:(...args)=>call('write',active??0,args.join('')),
    writeln:(...args)=>call('write',active??0,args.join('')+'\n'),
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

  const response=url=>{
    const body=call('load',0,String(url));
    if(!body)throw Error('Resource unavailable');
    return body;
  };
  class XHR {
    readyState=0;status=0;responseText='';responseType='';
    addEventListener=listen;removeEventListener=off;
    open(method,url){if(String(method).toUpperCase()!=='GET')throw Error('GET only');this.url=url;this.readyState=1;}
    send(body){
      if(this.readyState!==1||body!=null)throw Error('Invalid request');
      try{
        this.responseText=response(this.url);
        this.response=this.responseType==='json'?parse(this.responseText):this.responseText;
        this.status=200;
      }catch(_){this.status=0;}
      this.readyState=4;emit(this,'readystatechange');emit(this,this.status?'load':'error');emit(this,'loadend');
    }
    setRequestHeader(){}
  }
  const timers=new Map();
  let time=0,sequence=0;
  const later=(fn,delay,...args)=>{
    if(typeof fn!=='function'||sequence>=128)return 0;
    timers.set(++sequence,{fn,args,at:time+Math.max(0,Number(delay)||0)});
    return sequence;
  };
  const clear=id=>timers.delete(id);
  const noop=()=>{};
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
    setTimeout:later,clearTimeout:clear,setInterval:later,clearInterval:clear,
    requestAnimationFrame:fn=>later(fn,16,time+16),
    addEventListener:listen,removeEventListener:off,XMLHttpRequest:XHR,
    fetch:async (url,opts={})=>{
      if(String(opts?.method??'GET').toUpperCase()!=='GET' || opts?.body!=null)throw Error('GET only');
      const data=response(url);
      return {ok:true,status:200,url:call('resolve',0,String(url)),text:async()=>data,json:async()=>parse(data)};
    },
  });
  return Object.freeze({
    enter(id){active=id;},
    leave(){active=null;},
    loaded(id,success){
      active=null;
      const el=wrap(id);
      if(el)emit(el,success?'load':'error');
    },
    finish(){
      active=null;
      ready='interactive';emit(doc,'DOMContentLoaded');emit(globalThis,'DOMContentLoaded');
      ready='complete';emit(doc,'readystatechange');emit(globalThis,'load');
    },
    advance(limit){
      let next;
      for(const [id,task] of timers){
        if(task.at<=limit && (!next||next.task.at>task.at))next={id,task};
      }
      if(!next){time=Math.max(limit,time);return false;}
      timers.delete(next.id);time=next.task.at;
      try{next.task.fn(...next.task.args);}catch(_){}
      return true;
    }
  });
})();
''';
