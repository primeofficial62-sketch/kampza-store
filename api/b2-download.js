const { S3Client, GetObjectCommand } = require('@aws-sdk/client-s3');
const { getSignedUrl } = require('@aws-sdk/s3-request-presigner');
const cfg=()=>({region:process.env.B2_REGION,endpoint:process.env.B2_ENDPOINT||`https://s3.${process.env.B2_REGION}.backblazeb2.com`,bucket:process.env.B2_BUCKET_NAME,keyId:process.env.B2_KEY_ID,appKey:process.env.B2_APPLICATION_KEY});
const s3=()=>{const c=cfg();return new S3Client({region:c.region,endpoint:c.endpoint,forcePathStyle:true,credentials:{accessKeyId:c.keyId,secretAccessKey:c.appKey}})};
module.exports=async(req,res)=>{
 if(req.method!=='GET')return res.status(405).json({error:'GET only'});
 const c=cfg();if(!c.region||!c.bucket||!c.keyId||!c.appKey||!process.env.SUPABASE_URL||!process.env.SUPABASE_ANON_KEY)return res.status(503).json({error:'Storage is not configured.'});
 const token=(req.headers.authorization||'').replace(/^Bearer\s+/i,'');if(!token)return res.status(401).json({error:'Sign in required.'});
 const key=String(req.query.key||'');if(!key.startsWith('chat-files/')||key.includes('..')||key.length>500)return res.status(400).json({error:'Invalid file key.'});
 try{
  const a=await fetch(process.env.SUPABASE_URL+'/auth/v1/user',{headers:{apikey:process.env.SUPABASE_ANON_KEY,Authorization:'Bearer '+token}});
  if(!a.ok)return res.status(401).json({error:'Session expired.'});
  const q='messages?image_path=eq.'+encodeURIComponent(key)+'&select=id&limit=1';
  const r=await fetch(process.env.SUPABASE_URL+'/rest/v1/'+q,{headers:{apikey:process.env.SUPABASE_ANON_KEY,Authorization:'Bearer '+token}});
  if(!r.ok)return res.status(403).json({error:'Could not verify attachment access.'});
  const visible=await r.json();if(!Array.isArray(visible)||!visible.length)return res.status(403).json({error:'You cannot access this attachment.'});
  const url=await getSignedUrl(s3(),new GetObjectCommand({Bucket:c.bucket,Key:key}),{expiresIn:900});
  return res.status(200).json({url});
 }catch(e){console.error('B2 download error',e);return res.status(500).json({error:'Could not load attachment.'});}
};