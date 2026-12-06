const db = require('../database');

let GoogleGenAI = null;
try {
  GoogleGenAI = require('@google/genai').GoogleGenAI;
} catch (e) {
  // Si no está instalado aún, no rompe el arranque del servidor
}

let aiClient = null;

function getAIClient() {
  if (!aiClient && GoogleGenAI && process.env.GEMINI_API_KEY) {
    try {
      aiClient = new GoogleGenAI({ apiKey: process.env.GEMINI_API_KEY });
    } catch (err) {
      console.error('[Gemini Init Error]', err.message);
    }
  }
  return aiClient;
}

// 1. Agente de Ventas en Chats Privados
async function generateSalesResponse(username, customerMessage) {
  const client = getAIClient();
  if (!client) {
    return 'Hola, en breve un asesor de nuestro equipo te atenderá de forma personalizada.';
  }

  const catalogItems = db.getCatalog(username);
  if (!catalogItems || catalogItems.length === 0) {
    return '¡Hola! Gracias por comunicarte con nosotros. En un momento un asesor te atenderá con gusto.';
  }

  let catalogText = '=== CATÁLOGO OFICIAL Y AUTORIZADO ===\n';
  catalogItems.forEach((item) => {
    catalogText += `• [${item.type.toUpperCase()} #${item.item_number}]: ${item.content}\n`;
  });

  const systemInstruction = `Eres el asesor de ventas comercial oficial del negocio de ${username} en WhatsApp.
Tu objetivo es atender a clientes potenciales de forma amable, educada, concisa y comercial.

REGLAS ESTRICTAS DE NEGOCIO:
1. Basa tus respuestas ÚNICAMENTE en la información de este catálogo oficial:
${catalogText}
2. ESTÁ ESTRICTAMENTE PROHIBIDO inventar productos, servicios, precios, tiempos de entrega o promociones que no existan en el catálogo.
3. Si el cliente pregunta por algo que NO está en el catálogo, o si solicita negociar o una duda que no puedas responder con el catálogo, dile amablemente: "Con gusto, en un momento un asesor humano de nuestro equipo te atenderá de forma personalizada."
4. Respuestas cortas y directas para WhatsApp (máximo 2 a 3 oraciones, formato limpio, usando negritas con asteriscos y emojis amables).
5. No uses lenguaje robótico ni digas que eres una inteligencia artificial. Actúa como el asesor de la tienda.`;

  try {
    const response = await client.models.generateContent({
      model: 'gemini-2.5-flash',
      contents: customerMessage,
      config: {
        systemInstruction,
        temperature: 0.2
      }
    });

    return response.text ? response.text.trim() : null;
  } catch (err) {
    console.error('[AI Sales Error]', err.message);
    return 'Hola, en un momento uno de nuestros asesores te atenderá con gusto.';
  }
}

// 2. Generador de Variantes Anti-Ban
async function generateAdVariant(username, slotNumber, currentText) {
  const client = getAIClient();
  if (!client) {
    throw new Error('GEMINI_API_KEY no está configurada en el archivo .env o SDK no disponible.');
  }

  const systemInstruction = `Eres un copywriter experto en anuncios de WhatsApp de alta conversión.
Tu misión es reescribir y redactar una variante publicitaria fresca, atractiva y persuasiva a partir del anuncio existente para rotarlo y evitar bloqueos por repetición en WhatsApp (anti-ban).

REGLAS ESTRICTAS:
1. Mantén la misma oferta exacta, los mismos precios y la misma llamada a la acción.
2. Cambia los ganchos iniciales, la estructura de las frases y los emojis para que sea único y llamativo.
3. Respeta el formato de WhatsApp (negritas con asteriscos, viñetas limpias).
4. Devuelve ÚNICAMENTE el texto final del anuncio. No incluyas saludos, introducciones ni notas explicativas.`;

  try {
    const response = await client.models.generateContent({
      model: 'gemini-2.5-flash',
      contents: `Redacta una versión alternativa de este anuncio:\n\n${currentText}`,
      config: {
        systemInstruction,
        temperature: 0.35
      }
    });

    return response.text ? response.text.trim() : null;
  } catch (err) {
    console.error('[AI Variant Error]', err.message);
    throw err;
  }
}

module.exports = {
  generateSalesResponse,
  generateAdVariant
};
