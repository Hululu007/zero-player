// Runs inside the disposable page's closure. Time advances only when the
// renderer explicitly pumps one task, with a microtask checkpoint afterwards.
const legadoPageEvents = r'''
  const noop=()=>{};
  const timers=new Map();
  let time=0,sequence=0;
  const schedule=(fn,delay,repeat,args)=>{
    if(typeof fn!=='function'||sequence>=128)return 0;
    const wait=Math.max(repeat?4:0,Number(delay)||0);
    timers.set(++sequence,{fn,args,at:time+wait,interval:repeat?wait:0});
    return sequence;
  };
  const later=(fn,delay,...args)=>schedule(fn,delay,false,args);
  const every=(fn,delay,...args)=>schedule(fn,delay,true,args);
  const clear=id=>{timers.delete(Number(id));};
  const advance=(limit,canRun)=>{
    let next;
    for(const [id,task] of timers){
      if(task.at<=limit && (!next||next.task.at>task.at))next={id,task};
    }
    if(!next){time=Math.max(limit,time);return false;}
    if(!canRun)return true;
    const {id,task}=next;
    timers.delete(id);
    time=task.at;
    if(task.interval){
      task.at+=task.interval;
      timers.set(id,task);
    }
    try{task.fn.apply(globalThis,task.args);}catch(_){}
    return true;
  };
  const microtask=fn=>Promise.resolve().then(()=>{try{fn();}catch(_){}});
  const capture=opts=>opts===true||!!opts?.capture;
  const off=function(name,fn,opts){
    const list=events.get(this)?.get(String(name));
    if(!list)return;
    for(const item of list){
      if(item.fn===fn&&item.capture===capture(opts)){
        list.delete(item);
        item.signal?.removeEventListener('abort',item.remove);
      }
    }
  };
  const listen=function(name,fn,opts) {
    if(!fn||opts?.signal?.aborted)return;
    name=String(name);
    if(!events.has(this))events.set(this,new Map());
    const map=events.get(this);
    if(!map.has(name))map.set(name,new Set());
    const list=map.get(name), c=capture(opts);
    for(const entry of list)if(entry.fn===fn&&entry.capture===c)return;
    const item={fn,capture:c,once:!!opts?.once,signal:opts?.signal,
      remove:()=>off.call(this,name,fn,c)};
    list.add(item);
    item.signal?.addEventListener('abort',item.remove,{once:true});
  };
  const dispatch=function(event){
    if(!(event instanceof Event))throw TypeError('Expected event');
    const path=[this],name=event.type;
    if(ids.has(this)){
      let node=this;
      while((node=node.parentNode))path.push(node);
      if(path.at(-1)===doc)path.push(globalThis);
    }
    let current=null, immediate=false, phase=0;
    Object.defineProperties(event,{
      target:{value:this,configurable:true},srcElement:{value:this,configurable:true},
      currentTarget:{get:()=>current,configurable:true},
      eventPhase:{get:()=>phase,configurable:true},
      composedPath:{value:()=>current?path.slice():[],configurable:true},
      stopImmediatePropagation:{value:()=>{immediate=true;event.stopPropagation();},configurable:true}
    });
    const visit=(target,c)=>{
      current=target;
      phase=target===this?2:c?1:3;
      const list=events.get(target)?.get(name);
      for(const item of list?[...list]:[]){
        if(immediate)break;
        if(item.capture!==c||!list.has(item))continue;
        if(item.once)item.remove();
        try{
          if(typeof item.fn==='function')item.fn.call(target,event);
          else item.fn.handleEvent(event);
        }catch(_){}
      }
      if(!c&&!immediate){
        try{
          let handler=target['on'+name];
          if(__zpWatch&&name==='click'&&ids.has(target)&&!('onclick' in target)){
            const inline=target.getAttribute('onclick');
            if(inline && inline.length<=16384)handler=Function('event',inline);
          }
          if(typeof handler==='function'&&handler.call(target,event)===false)event.preventDefault();
        }catch(_){}
      }
    };
    for(let i=path.length-1;i>0&&!event.cancelBubble;i--)visit(path[i],true);
    if(!event.cancelBubble){visit(this,true);if(!immediate)visit(this,false);}
    if(event.bubbles)for(let i=1;i<path.length&&!event.cancelBubble;i++)visit(path[i],false);
    current=null;phase=0;
    return !event.defaultPrevented;
  };
  const emit=(target,name,bubbles=false)=>dispatch.call(target,
    new Event(name,{bubbles,cancelable:name==='click'}));
''';
